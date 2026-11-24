#!/usr/bin/env bash
# Build the Hub release APK with the voice-call bearer baked in, and prove it landed.
#
# The bearer has to reach the AOT snapshot as a compile-time define. Writing
#   SEC=$(cat ...) flutter build --dart-define=HUB_VOICE_BEARER=$SEC
# does NOT work: shell variable assignments on a command line take effect after the
# arguments are expanded, so $SEC expands to the empty string and the build silently
# ships a config with no bearer. The app then reports "not configured" and the call
# button looks broken. Hence: export first, build, then read the byte string back out
# of libapp.so and fail loudly if it is missing.
set -euo pipefail

: "${HUB_VOICE_BEARER:?export HUB_VOICE_BEARER=\$(cat ~/.hermes/credentials/hub_voice_secret) first}"

cd "$(dirname "$0")/.."
export PATH="${FLUTTER_BIN:-$HOME/Dev/flutter-sdk/flutter/bin}:$PATH"
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}"

flutter build apk --release --target-platform android-arm64 \
  --dart-define="HUB_VOICE_BEARER=$HUB_VOICE_BEARER" "$@"

APK=build/app/outputs/flutter-apk/app-release.apk
python3 - "$APK" "$HUB_VOICE_BEARER" <<'PY'
import sys, zipfile
apk, secret = sys.argv[1], sys.argv[2]
data = zipfile.ZipFile(apk).read('lib/arm64-v8a/libapp.so')
if secret.encode() not in data:
    sys.exit(f"FAIL: bearer is not in {apk} -- the define did not reach the AOT snapshot")
print(f"OK: bearer baked into {apk}")
PY
