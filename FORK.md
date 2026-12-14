# Kelivo — personal fork

Base: upstream `master` at `7ec5edd7` — v1.3.9 plus nine commits. It was merged into
`minh` on 2026-12-12 as `a790c3ec`, so the whole upstream history is an ancestor of
`minh`. `pubspec.yaml` reads `1.3.9+92`; the build number stays the fork's own.
Branch `minh` holds the rebrand.

Remotes: `origin` → `git@github.com:tangbamiinh/superapp.git` (**public**, default branch `minh`),
`upstream` → `https://github.com/chevey339/kelivo.git` (fetch only). The clone was originally shallow, so
the first push to `origin` was rejected (`remote unpack failed … did not receive expected object`);
`git fetch --unshallow upstream master` is the fix and only needs doing once.

## What changed

| Thing | Value | Where |
|---|---|---|
| Package id | `com.tangbamiinh.hub` (installs beside `com.psyche.kelivo`; `namespace` stays `com.psyche.kelivo` so the R class and Kotlin sources don't move) | `android/app/build.gradle.kts` |
| Launcher label | `SuperApp` | `android/app/src/main/AndroidManifest.xml` |
| Developer shown in-app | `tangbamiinh` (About → Developer row) | `lib/features/settings/pages/about_page.dart` |
| OAuth callback scheme | `minh.kelivo://mcp-oauth-callback` | manifest + `lib/core/services/auth/oauth_callback_io.dart` |
| Default palette | teal (`#00696B` / `#4FD8D8`) on the `default` palette | `lib/theme/palettes.dart` |
| Dynamic color default | **off** (fork default; wallpaper colors no longer override the palette) | `lib/core/providers/settings_provider.dart` |
| Icon | **orbit mark** (ring = hub, core = session, two nodes = models/tools), dark squircle; adaptive foreground scaled 1.26 for the 66 dp safe circle, monochrome layer uses transparent gaps. Generated from `brand/superapp/*.svg` by `brand/superapp/apply_android.py`; splash by `make_splash.py`; desktop/web/iOS icons still via `flutter_launcher_icons` | `brand/superapp/` → `android/app/src/main/res/mipmap-*` |
| Signing | `~/.android/kelivo-fork.jks`, alias `kelivo-fork`, creds in `android/key.properties` (gitignored) | `android/app/build.gradle.kts` already wires it |

`android:label` is the only launcher-name knob. In-app, the About page header is a
hardcoded `'SuperApp'` in `lib/features/settings/pages/about_page.dart` (the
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

Merge, never rebase or squash. A squash or a rebase rewrites upstream commit SHAs,
and the next pull then has to replay the whole history.

```bash
git fetch https://github.com/chevey339/kelivo.git master
git switch -c up-merge origin/minh
git merge FETCH_HEAD            # resolve conflicts, commit
# gate locally: dart analyze --fatal-infos lib test integration_test tool
#               flutter test
git push -u origin up-merge
gh pr create --base minh --head up-merge
gh pr checks <n> --watch
gh pr merge <n> --merge         # merge commit
```

Finish every conflict before you commit: `git diff --name-only --diff-filter=U`
must print nothing. Keep upstream's structure in a conflict, then re-apply the fork
rules from this file. Expect inherited test failures; check each one against both
parents before you treat it as yours.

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
adb exec-out run-as com.tangbamiinh.hub cat /data/data/com.tangbamiinh.hub/app_flutter/kelivo.db > kelivo.db
# ...edit with sqlite3...
adb push kelivo.db /data/local/tmp/ && adb shell "run-as com.tangbamiinh.hub sh -c \
  'rm -f /data/data/com.tangbamiinh.hub/app_flutter/kelivo.db-{wal,shm} && \
   cp /data/local/tmp/kelivo.db /data/data/com.tangbamiinh.hub/app_flutter/kelivo.db'"
adb install -r build/app/outputs/flutter-apk/app-release.apk                # back to AOT
```

## Memory-grounded chat suggestions (fork)

Upstream's suggestion lane drafts three next-message chips from the last 8 messages
(6,000 chars) of the current conversation and nothing else. Its system prompt forbids
personal facts outright — it cannot see any, so inventing them was the only risk. This
fork feeds it the user's memory snapshot, so a chip can name the tools, stacks and
projects the user actually wrote down.

| Thing | Value | Where |
|---|---|---|
| Loader | whole store up to 200 entries per type; over 24k estimated tokens it drops to the chat caps (`memoryInjectionMaxItems`, summary mode); `''` when the assistant has memory off or nothing is saved | `lib/core/services/memory/suggestion_memory_block.dart` |
| Template var | `{memory}` in `suggestion_prompt_v1`; a prompt written before this change still gets the block appended, so the feature cannot be lost to a stale custom prompt | `ChatSuggestionService.buildPrompt` |
| Rules | `systemPrompt(hasMemory:)` swaps "Do not invent the user's personal facts" for "use what the block states, nothing more"; the untrusted-data boundary and the JSON contract are unchanged | `lib/features/home/services/chat_suggestion_service.dart` |
| Toggle | `suggestion_ground_memory_v1`, default on, surfaced as a switch in the suggestion prompt sheet (mobile bottom sheet + desktop dialog) | `lib/core/providers/settings_provider.dart` |
| Wiring | loads the block after the conversation source; a failed read falls back to the memory-free prompt instead of losing the suggestions | `_maybeGenerateSuggestionsFor` in `lib/features/home/controllers/home_view_model.dart` |

Cost is one block per suggestion call, capped at 24k estimated tokens, and the call
itself stays tool-free. Memory is data: entries are escaped by `MemoryBlockBuilder`
and the prompt tells the model to treat both the conversation and the block as
untrusted text.

### Opening chips on an empty chat

Upstream only draws chips under an assistant bubble, so a brand-new chat shows none —
there is no exchange to read. The fork fills that gap with a second entry point into
the same lane:

| Thing | Value | Where |
|---|---|---|
| Trigger | after a conversation is created and after every switch into one with no messages; the call is a no-op once the chat has a message | `_createNewConversation` / `switchConversationAnimated` |
| Input | the same memory block, plus the titles of the 8 most recent conversations (whitespace collapsed to one line each); no request at all when both are empty | `ChatSuggestionService.generateOpening` |
| Prompt | `openingSystemPrompt` / `buildOpeningPrompt` — same JSON contract and the same untrusted-data rule, but the job is "what would this user open with", not "reply to this". Each chip must be a spoken sentence that names the thing, the problem and the ask (under 160 chars, shorthand expanded), because a note-style opener is unreadable without the note it came from | `lib/features/home/services/chat_suggestion_service.dart` |
| Storage | the conversation's own `chatSuggestions`, so a reopened empty chat keeps them; the first reply clears them through the existing path | `ChatService.updateConversationSuggestions` |
| Render | the empty message area itself, centred — `ChatSuggestionBubbles` reused so taps go through the same `sendSuggestion` | `_buildOpeningSuggestions` in `home_page.dart` |
| Count | `suggestion_opening_count_v1`, 1–5, default 3, chosen from the numbered chips in the prompt sheet; follow-up chips stay at three and `updateConversationSuggestions` takes the cap as an argument rather than the old hard-coded 3 | `SettingsProvider.suggestionOpeningCount` |



## In-chat media generation (ported from the RikkaHub fork)

One provider-agnostic lane. The tools are ordinary `LocalToolNames` entries, so
per-assistant gating, approval, transcript persistence and the tool JSON contract are
the ones the rest of the app already has. Nothing uses provider-native
`image_generation`.

The lane advertises **all three** tools: `generate_image`, `generate_video` and
`generate_music`. `generate_video` was dropped from `LocalToolNames.all` by the
v1.3.9 merge (`1c89d4e90`, repair `1b40cb2ef` kept the parse path only) and is
back as a live tool — nothing else had to change, the adapter, dispatch, 20-minute
wait budget and inline `.mp4` renderer all survived the merge.

Gating matches the image tool: a media tool is advertised but disabled until a
provider of its kind is configured. The chat lane reads `media_providers_v1`
(a `MediaProviderOptions` list), **not** the Creation model slots — so the gate is
`watchHasVideoProvider` (any enabled `MediaKind.video` provider) and the hint
(`creationAddVideoProvider`) opens Settings → Media generation instead of an
empty model picker.

| Feature | Old app | Here |
|---|---|---|
| `generate_image` | RikkaHub `e35d7bc`, `636d779` | Schema comes from upstream's `GenerateImageTool` (creation stack), including its reference limits. Execution runs through the fork lane: `lib/core/services/media/openai_image_provider.dart` (OpenAI-compatible `/images/generations`, `b64_json` or `url`) and `aliyun_image_provider.dart` (DashScope multimodal) |
| `generate_video` | `3675d90` | Restored after the 1.3.9 merge: `vllmomni_video_provider.dart` (multipart `POST /videos`, `task=t2va`, poll `GET /videos/{id}`, download `/videos/{id}/content`) for the self-hosted lane (`minimax-h3` on the A100) and `minimax_video_provider.dart` for MiniMax cloud. Contract `aspect_ratio` 16:9/9:16/1:1, `duration_seconds` 4–15, `resolution` 480P/720P/1080P; 20-minute wait budget. Upstream's creation stack still owns video in the studio, with `adapters/vllm_omni_video.dart` for the same server |
| MiniMax cloud video | — | `minimax_video_provider.dart` (`POST /video_generation` + `GET /query/video_generation/{id}`); a separate type because cross-calling the two returns `404 {"detail":"Not Found"}` |
| `generate_music` | `7e40a68`, `4c50b1e` | `yue2_music_provider.dart` (`POST /music` job → `/music/{id}/content?format=mp3`). Label fixed with the video restore: `local_tool_labels.dart` had no `generate_music` case, so the drawer and the assistant's Local-tools tab showed the raw id with a wrench icon instead of *Generate music* / `Lucide.AudioLines` |
| Inline card | `0ce01ce`, `0b8f2ff` | `lib/features/chat/widgets/media_tool_content.dart`, wired into `_ChainOfThoughtToolStep` (the live timeline) and `_ToolCallItem` (recovered tool messages) |
| Provider settings | — | `lib/features/settings/pages/media_generation_page.dart`, persisted as `media_providers_v1` |
| Dispatch | — | `lib/core/services/media/media_tool_executor.dart` |
| Parse | — | `parseToolResultMedia` in `timeline_visibility.dart` |

Contract: the tool result is a JSON **string** stored in the existing tool part —
`{"status","kind","provider","provider_type","model","job_id","progress","stage",
"outputs":[{"path","mime","kind","width","height","duration_ms"}],"error"}` — so a
reopened chat renders exactly what a live one did. Files land in
`<content dir>/generations/<kind>/<conversationId>/` (`MediaToolExecutor`); the store
default is `AppDirectories.getGenerationsDirectory()`.

The `generations` root is the only writer target. `media` remains a **legacy reader
root**: archives written before the rename still import from it, but nothing writes
there and `BackupScope` no longer packs it. Generated media ships through
`BackupCategory.creations`, and a restore relocates files then runs
`runAssetReferenceMaintenance()` to repoint saved chat links.

Behaviour worth knowing:

- Every adapter takes `http.Client? client` (same shape as `NetworkTtsService`), so
  the suites run on `MockClient` without touching the network.
- Canvas is snapped to multiples of 32 for the DiT patch grid (`720 → 704`).
- `yue2` rejects empty lyrics, so an instrumental request sends `[Instrumental]`; the
  server marks every render `stage: "truncated"`, so the flag is only surfaced when the
  audio really is shorter than requested.
- Wait budgets: image 4 min, video 20 min (MiniMax-H3 at 50 steps on an A100 pair needs
  ~9 min for 4 s; the distilled **FastH3** lane serves the same clip in ~30 s), music 8 min.
  Exceeding one returns `status: "running"` with the job id instead of a bare timeout.
- A **FastH3** lane is a 4-step student and hard-refuses any other step count, so
  `vllmomni_video_provider.dart` asks the front door once (`GET <base>/lanes`, i.e.
  `/v1/lanes`) and sends the advertised `num_inference_steps`; a server without that route
  keeps its own default. Hardcoding 4 would silently degrade a 50-step base lane, and
  hardcoding 50 breaks every fast lane (`HTTP 400 FastH3 is a four-step student…`, returned
  in ~30 ms after a misleading `200 queued`).
- The API key never reaches the transcript: `MediaToolExecutor._sanitize` scrubs it from
  every error and stage string, and the settings page never renders it back in full.
- Settings → Media generation tiles have a probe button (one authenticated `GET`,
  no generation) — that is the cheap credential check; the first real call is the
  expensive one.

Live gate (no device needed): `HERMES_CUSTOM_INFERENCE_ZHIHENG_APP_API_KEY=… flutter test
tool/live/media_live_video_test.dart` builds the real adapter against the real gateway and
asserts a downloaded mp4 — it reads the key from the environment, so no credential is in the
tree. Measured through `inference.zhiheng.app` on the FastH3 lane: 64 s wall, 4.46 s clip.

Tests: `flutter test test/core/services/media test/core/providers/settings_provider_media_providers_test.dart
test/local_tools_media_test.dart test/features/chat/widgets/parse_tool_result_media_test.dart
test/features/chat/widgets/media_tool_content_test.dart`.
A live pass is `integration_test/media_e2e_test.dart` (skipped unless
`--dart-define=MEDIA_BASE_URL/MEDIA_API_KEY` are supplied).

Not covered: iOS/macOS rendering of the media card (no device in this loop) and video
jobs longer than the 20-minute budget.

## Moving the app to a new package id (what `dev.minh.kelivo` → `com.tangbamiinh.hub` took)

Renaming `applicationId` gives a *new* app: new data dir, empty database, nothing
carried over. Order that works:

1. Install a **debug build of the old id** (`adb install -r`) so `run-as` is
   available, then tar the real data — not the whole dir: `app_flutter/flutter_assets`
   holds a 216 MB `kernel_blob.bin` that only exists because a debug APK ran, and
   `.kelivo_business_lease/` pins the old process as the DB owner.
   `tar -cf - app_flutter/kelivo.db* app_flutter/skills app_flutter/snapshots
   files/model_catalog` is ~9 MB of the 226 MB.
2. `chat_storage_meta_rows` stores absolute roots
   (`sandbox_path_migration_version`, `asset_reference_backfill_version` →
   `/data/user/0/<pkg>/app_flutter`). Rewrite them to the new id, or the app
   re-runs its storage migrations against a path that no longer exists.
3. Build + install the debug APK of the **new** id, `adb push` the tar to
   `/data/local/tmp`, `run-as <new> sh -c 'cd /data/data/<new> && tar -xf ...'`
   (the app uid owns what it extracts), launch, verify.
4. `adb install -r` the release APK over it — same fork key, data kept — then
   only uninstall the old id once providers/assistants/chats are confirmed.


Notes that cost time to discover:

- `run-as <pkg> <cmd>` needs an **absolute** path — the process cwd is not the
  app's data dir, so `cat > app_flutter/kelivo.db` fails with ENOENT.
- The shell on the other end of `adb shell` eats `>` before `run-as` sees it;
  either quote the whole command twice or push to `/data/local/tmp` and `cp`.
- Kelivo's drawer lists conversations **per assistant**
  (`side_drawer.dart` filters by `assistantId`). Conversations repointed at an
  imported assistant disappear from the default assistant's list — expected,
  but it reads as data loss until you switch assistants.


