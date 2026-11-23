# Kelivo — personal fork

Base: upstream `v1.3.7+89` (`e0832d2`). Branch `minh` holds the rebrand.

## What changed

| Thing | Value | Where |
|---|---|---|
| Package id | `dev.minh.kelivo` (installs beside `com.psyche.kelivo`) | `android/app/build.gradle.kts` |
| Launcher label | `Kelivo M` | `android/app/src/main/AndroidManifest.xml` |
| OAuth callback scheme | `minh.kelivo://mcp-oauth-callback` | manifest + `lib/core/services/auth/oauth_callback_io.dart` |
| Default palette | teal (`#00696B` / `#4FD8D8`) on the `default` palette | `lib/theme/palettes.dart` |
| Dynamic color default | **off** (fork default; wallpaper colors no longer override the palette) | `lib/core/providers/settings_provider.dart` |
| Icon | teal K monogram, regenerated for all platforms | `assets/app_icon*.png` → `dart run flutter_launcher_icons` |
| Signing | `~/.android/kelivo-fork.jks`, alias `kelivo-fork`, creds in `android/key.properties` (gitignored) | `android/app/build.gradle.kts` already wires it |

`android:label` is the only launcher-name knob; in-app "Kelivo" strings live in
`lib/l10n/app_en.arb` (`aboutPageAppName`) and need `flutter gen-l10n` after edits.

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
