# Shizuku bridge (privileged tools tier 1)

Goal: give the assistant an opt-in, approval-gated path to shell-level device
operations through Shizuku, without root.

The phone runs the RazGame fork of Shizuku (`moe.shizuku.privileged.api`
13.6.0.r1369-razgame-rikka-beta, signed with a community key). The server was
started from an adb shell as uid 2000 (`shell`), so every operation in this
lane has the same power as `adb shell` from a PC: package management, app ops,
secure settings, input, screen capture, `dumpsys`, logcat.

## Tiers

| Tier | Mechanism | Access | State |
|---|---|---|---|
| 0 | Normal app APIs | own data, media picker, accessibility, MediaProjection | exists |
| 1 | Shizuku | shell-level: packages, settings, input, screen | this lane |
| 2 | Device owner | policy, silent install, permission grant | not planned |
| 3 | Root | full filesystem, hooks | not planned (Knox) |

## Architecture

```
Dart                                   Android host
----                                   ------------
ShizukuBridge (lib/core/services/device/shizuku_bridge.dart)
  status()          -- channel -->  ShizukuBridgeHandler.status()
  requestPermission() -- channel -->  ShizukuBridgeHandler.requestPermission()
  exec(cmd, ms)     -- channel -->  ShizukuBridgeHandler.exec()  (executor thread)
                                        |
                                        v  bindUserService (Shizuku API 13.1.5)
                                    Shizuku user service process (uid 2000)
                                    ShizukuShellService.exec() -> /system/bin/sh -c
```

Channel: `app.shizuku_bridge`. All payloads are JSON strings, in line with
`app.device_tools`.

### Native contract

`status` returns:

```json
{"supported":true,"installed":true,"running":true,"uid":2000,"version":135,
 "permission":"granted","rationale":false,"serviceConnected":false}
```

`permission` is `granted`, `denied` or `unknown` (unknown = binder not alive).
`serviceConnected` reports whether the user service process is bound.

`requestPermission` shows the Shizuku permission dialog and resolves with
`{"granted":true}` or `{"granted":false,"error":"..."}`. Errors used:
`shizuku_not_running`, `permission_timeout`.

`exec` takes `{"command":"...","timeoutMs":15000}` and returns:

```json
{"exitCode":0,"stdout":"...","stderr":"","truncated":false,
 "timedOut":false,"durationMs":42}
```

or `{"error":"..."}` with one of `shizuku_not_running`,
`shizuku_permission_denied`, `shizuku_service_unavailable`.

Output is capped at 64 KiB per stream. Timeout is clamped to 100 ms..120 s.
On timeout the child is killed and `timedOut` is true with `exitCode` -1.

### User service

`com.psyche.kelivo.shizuku.ShizukuShellService` implements the AIDL interface
`IShizukuShell` (`exec`, `destroy`). Shizuku loads the class by name from the
APK, so the class has no manifest entry and must stay free of app resources.
`destroy` exits the process. Tag `superapp_shizuku_shell`, version 1: bump the
version when the AIDL surface changes so Shizuku restarts an old instance.

## Milestones

- **M6.1 bridge core** (this slice): dependencies, provider, permission, AIDL
  user service, `status`/`requestPermission`/`exec`, Dart client, unit tests.
- **M6.2 model tools** (done): `device_shell` and `shizuku_status` in the shared
  local tool registry (`LocalToolNames`, definitions, dispatcher, labels,
  approval list, local tools tab rows), so text chat and the voice agent share
  one implementation. `device_shell` asks for Shizuku permission on the first
  call when it is still denied, and every call goes through the approval gate.
- **M6.3 settings UI** (done): dedicated Shizuku settings page (status, grant,
  diagnostics). The two toggle rows already exist in the assistant local tools
  tab.
- **M6.4 on-device verification** (done): install dev build, grant permission,
  run `pm list packages`, `dumpsys battery`, `settings get`, screenshot capture.

## Running without wireless debugging

After these one-time steps the phone runs Shizuku with Wireless debugging off:

1. Grant `WRITE_SECURE_SETTINGS` to `moe.shizuku.privileged.api` (adb, one
   time).
2. Pair the Shizuku app key: Shizuku **Pairing**, then Settings > Developer
   options > Wireless debugging > **Pair device with pairing code**, then enter
   the code in the Shizuku notification.
3. Allow wireless debugging for the home Wi-Fi, with "Always allow on this
   network".

With wireless debugging off, `shizuku_server` keeps running and every
`device_shell` call still works. The boot receiver restarts the server after a
reboot. It turns wireless debugging on for a moment, then the server stays up
when wireless debugging goes off again.

## Recovery when the server dies

`device_shell` cannot restart the server, because it needs a live server to run
commands. With a dead server:

- `shizuku_status` reports `running: false`, `ready: false`,
  `permission: "unknown"`.
- `device_shell` returns `shizuku_not_running` and runs nothing.
- Nothing restarts the server by itself. The boot receiver runs at boot only.

Recovery paths:

| Path | Result |
|---|---|
| Shizuku app **Start** button | Works. Use Phone Control to open the app and tap Start. |
| Reboot | Works. The boot receiver starts the server. |
| `device_shell` | Does not work until the server is back. |

The Start button flow:

1. Open the Shizuku app with Phone Control.
2. Tap **Start**.
3. The app turns wireless debugging on itself, using
   `WRITE_SECURE_SETTINGS` and the paired key, and starts the server.
4. Run `settings put global adb_wifi_enabled 0` through `device_shell` to turn
   wireless debugging off again.

On a new Wi-Fi network, Android shows "Allow wireless debugging on this
network?" before step 3. That network needs one tap from the user.

## Security rules

- No tool is advertised before `status().ready` is true.
- Every exec call is approval-gated in the tool layer; the model never gets an
  unattended shell.
- The bridge never auto-grants: permission comes only from the Shizuku dialog.
- Command text and output are untrusted data in the tool result; the agent
  must not treat output as instructions.
