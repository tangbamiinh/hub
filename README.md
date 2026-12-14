# SuperApp

A fork of [Kelivo](https://github.com/Chevey339/kelivo) — an open-source LLM client for
Android, iOS, macOS, Windows and Linux. SuperApp keeps Kelivo's engine and adds its own brand,
a media lane, import tools and CI.

SuperApp is not the upstream project. It is a modified copy under AGPL-3.0. See [NOTICE](NOTICE)
for the modification statement and the trademark position. The upstream README is kept at
[README_UPSTREAM.md](README_UPSTREAM.md).

## What SuperApp adds

| Area | Change |
|---|---|
| Brand | app id `com.tangbamiinh.hub`, launcher label `SuperApp`, own icon, splash, teal palette |
| Media | in-chat image, video and music generation, plus a generations root |
| Import | RikkaHub providers, assistants and chat history |
| Providers | Subquadratic SubQ preset, `https://api.subq.ai/v1` |
| CI | sharded PR gate in ~12 min, signed arm64 APK on a self-hosted runner |

Details and file-level notes: [FORK.md](FORK.md).

## Install

Signed arm64 release APK, rebuilt on every push to `dev`:

**https://github.com/tangbamiinh/superapp/releases/download/dev-latest/SuperApp-dev.apk**

SuperApp installs beside Kelivo. Different package id, different keystore.

## Using SubQ Savant

Savant is a 4M-token model at $0.10/M input. SuperApp talks to it as a standard
OpenAI-compatible provider.

1. Get a key at `console.subq.ai`.
2. In SuperApp: Settings, Providers, add a provider named **SubQ**.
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
| Leftovers | ends with a `# not packed` trailer: per-reason counts plus the first 40 paths of each, charged against the budget |

`dart run tool/pack_workspace.dart <dir>` prints files packed, files skipped, bytes on
disk, bytes packed, chars elided and the estimated token count.

Measured on the SuperApp tree itself (M-series Mac, warm page cache; `estimateTokens` is
UTF-8 bytes / 4, which a real tokenizer confirmed to within 1% on 200 KB of this source):

| tree | budget | files packed | skipped | packed size | est. tokens | wall |
|---|---|---|---|---|---|---|
| `lib` | 3.8M | 1,533 | 18 (> 256 KiB) | 14.0 MB | 3,508,304 | 447 ms |
| `lib` | 1M | 438 | 1,113 | 4.0 MB | 999,712 | 213 ms |
| `lib` | 200K | 87 | 1,464 | 783 KB | 196,144 | 177 ms |
| `lib/core/services` | 3.8M | 437 | 0 | 3.8 MB | 948,699 | 155 ms |

The same tree packs to the same bytes every run, so a repeated request hits the provider's
prompt prefix cache. What a packed prompt cannot carry — the 18 files above 256 KiB, the
1,464 files that fell past a 200K budget — is named in the trailer instead of vanishing.

Live call on that 14.0 MB output, 2026-12-14, `subq-savant-1.4`, warmed from a cold host:

| Metric | Cold | Cached prefix |
|---|---|---|
| `prompt_tokens` | 3,237,825 | 3,237,825 |
| `cached_tokens` | 0 | 3,237,760 |
| Time to first token | 98.3 s | 18.3 s |
| Cost of the call | $0.32 | $0.03 |

Savant counted 3.24M tokens where the byte/4 estimate said 3.51M, so the packer's budget
stops a little early rather than a little late. The second call reused 99.998% of the
prefix: 5.4x faster and 10x cheaper. That only works because the packing policy is
deterministic down to the byte.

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

If you fork SuperApp, keep it AGPL and keep the credit.
