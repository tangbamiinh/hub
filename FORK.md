# Kelivo — personal fork

Base: upstream `v1.3.7+89` (`e0832d2`). Branch `minh` holds the rebrand.

## What changed

| Thing | Value | Where |
|---|---|---|
| Package id | `dev.minh.kelivo` (installs beside `com.psyche.kelivo`) | `android/app/build.gradle.kts` |
| Launcher label | `Hub` | `android/app/src/main/AndroidManifest.xml` |
| Developer shown in-app | `tangbamiinh` (About → Developer row) | `lib/features/settings/pages/about_page.dart` |
| OAuth callback scheme | `minh.kelivo://mcp-oauth-callback` | manifest + `lib/core/services/auth/oauth_callback_io.dart` |
| Default palette | teal (`#00696B` / `#4FD8D8`) on the `default` palette | `lib/theme/palettes.dart` |
| Dynamic color default | **off** (fork default; wallpaper colors no longer override the palette) | `lib/core/providers/settings_provider.dart` |
| Icon | teal K monogram, regenerated for all platforms | `assets/app_icon*.png` → `dart run flutter_launcher_icons` |
| Signing | `~/.android/kelivo-fork.jks`, alias `kelivo-fork`, creds in `android/key.properties` (gitignored) | `android/app/build.gradle.kts` already wires it |

`android:label` is the only launcher-name knob. In-app, the About page header is a
hardcoded `'Hub'` in `lib/features/settings/pages/about_page.dart` (the
`aboutPageAppName` arb string is kept in sync for other surfaces), and the
accessibility service labels are per-locale in `android/app/src/main/res/values*/phone_control.xml`.
Anything brand-visible also needs a `flutter gen-l10n` pass after arb edits.

## Toolchain

Flutter **3.47.6** (Dart 3.13.7) — upstream CI pins this. Flutter 3.50 refuses the
project's Gradle 8.14 (`minimum supported 9.3.1`) and AGP 8.12.1 does not support
Gradle 9, so do **not** upgrade one without the other.

```bash
export PATH="/Users/minh/Dev/flutter-sdk/flutter/bin:$PATH"
export JAVA_HOME=/opt/homebrew/opt/openjdk@17
cd ~/Dev/kelivo
flutter pub get
flutter build apk --release --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

NDK 28.2.13676358 required (installed). `tool/fetch_proot.sh` unpacks the pinned
Termux PRoot runtime from `dependencies/termux/*.tar.xz` — no network needed.

## Changing the look

- Palette: `lib/theme/palettes.dart` → `ThemePalettes.defaultPalette`. Primary
  family is `primary` / `onPrimary` / `primaryContainer` / `onPrimaryContainer` /
  `inversePrimary` / `surfaceTint`, light + dark.
- Icon: `assets/app_icon.png` (web/windows), `app_icon_2.png` (legacy + iOS),
  `app_icon_dark.png` (iOS dark), `app_icon_fg.png` (adaptive foreground), then
  `dart run flutter_launcher_icons`.
- Name: manifest label (launcher) + `app_en.arb` (about page).

## Pulling upstream later

```bash
git fetch https://github.com/chevey339/kelivo.git master
git rebase FETCH_HEAD     # branch minh
```

## Migrating chat history from another app

`tool/rikkahub_import.py <rikka_hub.db> <kelivo.db>` converts a RikkaHub
backup DB into this app's schema (`conversation_rows` / `message_rows` /
`message_part_rows`). It only INSERTs — the target must be a DB the app itself
created (schema v5), because the DDL is drift-generated.

Procedure, all on-device (no root):

1. RikkaHub → Settings → Data Backup → Export to File (writes a zip to
   `/sdcard/Download`). Pull + unzip it; `rikka_hub.db` is inside.
2. Get a Kelivo DB to seed: launch the app once so it creates
   `app_flutter/kelivo.db`, then read it back. `adb shell run-as` only works on
   a debuggable build — but **`isDebuggable = true` on a release/AOT build
   aborts at startup** (`dart.cc: 799 unreachable code`, SIGABRT), so the
   release APK cannot be used for this. Either ship a debug build signed with
   the fork key, or restore a DB that came out of the app's own backup.
3. Run the converter with `--assistant-id <id>` (find ids in `assistant_rows`).
4. Push the file back over `app_flutter/kelivo.db` **after deleting
   `kelivo.db-wal` / `kelivo.db-shm`**, then relaunch.

Carried over: conversations, titles, timestamps, roles, text, reasoning
(renders as the "Deep Thinking" block), tool calls (`{"id","name",
"arguments","content","server"}` → native tool rows), token usage.
Not carried over: attachments/media, RikkaHub assistants, providers, memory
files, world books, workspace state.

### Providers and assistants

`tool/rikkahub_config.py <settings.json> <kelivo.db>` writes `provider_rows`
and `assistant_rows`, then repoints the imported conversations:

- Only providers with a non-empty `apiKey` are imported — the rest of
  RikkaHub's list is upstream's factory presets, and Kelivo seeds its own.
- Payloads are **cloned from a row the app wrote** (`load_template`) and then
  patched, so drift's column list, the settings router's field validation and
  the JSON contract track whatever build produced the database. Inventing a
  payload by hand is the failure mode.
- Providers land at the top of the list (existing rows get shifted by N).
- Assistant UUIDs are preserved, so `conversation_rows.assistant_id` can point
  at the same identity it did in RikkaHub.

Getting the database in and out needs `run-as`, i.e. a **debug build signed
with the fork key** — `debug` reuses `signingConfigs["release"]` precisely so
`adb install -r` can swap release↔debug in place without losing app data:

```bash
flutter build apk --debug --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-debug.apk   # data preserved
adb exec-out run-as dev.minh.kelivo cat /data/data/dev.minh.kelivo/app_flutter/kelivo.db > kelivo.db
# ...edit with sqlite3...
adb push kelivo.db /data/local/tmp/ && adb shell "run-as dev.minh.kelivo sh -c \
  'rm -f /data/data/dev.minh.kelivo/app_flutter/kelivo.db-{wal,shm} && \
   cp /data/local/tmp/kelivo.db /data/data/dev.minh.kelivo/app_flutter/kelivo.db'"
adb install -r build/app/outputs/flutter-apk/app-release.apk                # back to AOT
```

Notes that cost time to discover:

- `run-as <pkg> <cmd>` needs an **absolute** path — the process cwd is not the
  app's data dir, so `cat > app_flutter/kelivo.db` fails with ENOENT.
- The shell on the other end of `adb shell` eats `>` before `run-as` sees it;
  either quote the whole command twice or push to `/data/local/tmp` and `cp`.
- Kelivo's drawer lists conversations **per assistant**
  (`side_drawer.dart` filters by `assistantId`). Conversations repointed at an
  imported assistant disappear from the default assistant's list — expected,
  but it reads as data loss until you switch assistants.


