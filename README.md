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

## Pack a whole workspace into one request

`WorkspacePacker` flattens a directory into one prompt-ready string, so a 4M-token model
can read the entire project in a single call: no chunking, no index, no retrieval.

```bash
dart run tool/pack_workspace.dart ~/Dev/project --out=/tmp/pack.txt
```

Policy, all deterministic and reported:

| Decision | Rule |
|---|---|
| Visit order | path order, so the same tree always packs to the same bytes |
| Skipped dirs | `.git`, `build`, `node_modules`, `.dart_tool`, `dist`, `target`, and friends |
| Binary files | skipped, detected by a NUL byte in the first 8 KiB |
| Oversized files | skipped above 256 KiB, with the reason recorded |
| Long text | keeps head 16 KiB and tail 8 KiB, with an explicit char count for the gap |
| Budget | stops at 3.8M tokens and marks the rest `budget exhausted` |

`dart run tool/pack_workspace.dart <dir>` prints files packed, files skipped, bytes on
disk, bytes packed, chars elided and the estimated token count.

Measured on 2026-12-14, `subq-savant-1.4`, Flutter 3.47.6, one A100 host:

| Metric | Hub `lib/` | Whole repository |
|---|---|---|
| Files packed / skipped | 1,533 / 18 | 2,553 / 3,338 |
| On disk | 31.0 MB | 90.0 MB |
| Packed | 14.0 MB | 15.2 MB |
| Chars elided | 5,262,160 | 5,250,359 |
| Tokens, tool estimate | 3,507,600 | budget exhausted at 3,800,000 |
| Tokens, Savant `prompt_tokens` | 3,237,825 | — |
| Time to first token, cold | 98.3 s | — |
| Time to first token, cached prefix | 18.3 s | — |
| Cost, cold | $0.32 | — |
| Cost, cached prefix | $0.03 | — |

The second call hit the prefix cache for 3,237,760 of 3,237,825 tokens, so a repeat pass
is 5.4x faster and 10x cheaper. That is why the policy is deterministic: the same tree must
pack to the same bytes or the cache never hits.

Read the first column against the alternative. A 200K-token model cannot hold `lib/`; it
would need 16 chunked calls, one per slice, and no slice sees the rest. The packer prints
`budget exhausted` instead of silently truncating when a tree overflows.

The tool needs plain Dart only: `workspace_packer.dart` imports `text_token_size.dart`,
never Flutter. `dart run` works without `flutter pub get`.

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
