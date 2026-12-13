# Hub

A fork of [Kelivo](https://github.com/Chevey339/kelivo) — an open-source LLM client for
Android, iOS, macOS, Windows and Linux. Hub keeps Kelivo's engine and adds its own brand,
a media lane, import tools and CI.

Hub is not the upstream project. It is a modified copy under AGPL-3.0. See [NOTICE](NOTICE)
for the modification statement and the trademark position. The upstream README is kept at
[README_UPSTREAM.md](README_UPSTREAM.md).

## What Hub adds

| Area | Change |
|---|---|
| Brand | app id `com.tangbamiinh.hub`, launcher label `Hub`, own icon, splash, teal palette |
| Media | in-chat image, video and music generation, plus a generations root |
| Import | RikkaHub providers, assistants and chat history |
| Providers | Subquadratic SubQ preset, `https://api.subq.ai/v1` |
| CI | sharded PR gate in ~12 min, signed arm64 APK on a self-hosted runner |

Details and file-level notes: [FORK.md](FORK.md).

## Install

Signed arm64 release APK, rebuilt on every push to `dev`:

**https://github.com/tangbamiinh/kelivo/releases/download/dev-latest/Hub-dev.apk**

Hub installs beside Kelivo. Different package id, different keystore.

## Using SubQ Savant

Savant is a 4M-token model at $0.10/M input. Hub talks to it as a standard
OpenAI-compatible provider.

1. Get a key at `console.subq.ai`.
2. In Hub: Settings, Providers, add a provider named **SubQ**.
3. The base URL fills itself in as `https://api.subq.ai/v1`. Paste the key.
4. Pick `subq-savant-1.4` (4M context) or `subq-snap-1.3` (decision model, 136 ms).

The model list is read from `/v1/models`, so new SubQ models appear without an app update.

Two behaviours worth knowing: Savant returns its reasoning separately from the answer, and
its prompt prefix cache is automatic, so a repeated long context is billed at the cached
rate.

## Build

Flutter 3.47.6 / Dart 3.13.5. Do not upgrade Flutter alone: Gradle 8.14 and AGP 8.12.1 pin
each other.

```bash
flutter pub get
flutter build apk --release --target-platform android-arm64
```

Signing reads `android/key.properties`, which is gitignored. CI supplies the same values
from repository secrets.

## Licence and credit

AGPL-3.0, inherited from Kelivo. Every upstream copyright notice is preserved and the full
upstream history is an ancestor of `minh`.

If you fork Hub, keep it AGPL and keep the credit.
