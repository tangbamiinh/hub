# SuperApp

SuperApp is my fork of [Kelivo](https://github.com/Chevey339/kelivo), a cross-platform chat app. I use it to work on code from my phone. In the same chat, I can inspect a diff, run a command in an Android Linux sandbox, or connect to a server over SSH. That’s how I made the demo: I started the render on a remote GPU machine from my phone and pushed the changes to GitHub.

[Download the Android arm64 APK](https://github.com/tangbamiinh/superapp/releases/download/dev-latest/SuperApp-dev.apk) · [Fork changes](FORK.md) · [Original README](README_UPSTREAM.md) · [Modification notice](NOTICE)

## What SuperApp is

Kelivo provides the chat interface, workspace tools, MCP support and optional Android phone control. You choose the model provider. Chats and keys are stored locally, but a remote model receives the content you send. Check source files for secrets before sharing them.

For this fork I added a SubQ provider preset and a command-line tool called [WorkspacePacker](lib/core/services/workspace/workspace_packer.dart). It turns a directory into a text file and reports what it left out. The packer runs from the repository, not from a button in the APK.

## What Savant could see

I asked Savant which provider in SuperApp points to `api.subq.ai`. It answered `NOT FOUND`.

The URL is in [`settings_provider.dart`](lib/core/providers/settings_provider.dart). I checked the end of the prompt. The packer had skipped that file because it exceeded 256 KiB. The model had room for more code, but my tool had already left it out.

The same response correctly identified `WorkspacePacker` and its default budget of 3,800,000 tokens. The request used 3,241,546 prompt tokens with no cached tokens. The first token arrived after 97.3 seconds. Estimated cost: $0.32.

## Keep the file you need

I added `--include-full` so I could keep the settings file intact without changing the default for every file. I packed `lib/` again and asked Savant to find the URL and explain the size rules from a second file. It cited both files and got both rules right.

The follow-up used **3,346,923 input tokens**, with no cached tokens. The first streamed delta arrived after **96.25 seconds**. Estimated cost: **$0.335**. See the [recorded question, answer and usage](examples/savant/run.json).

## Try the comparison

From the repository root, run:

```sh
flutter pub get
dart run tool/pack_workspace.dart lib --max-tokens=200000 --out=/tmp/small.txt
dart run tool/pack_workspace.dart lib --out=/tmp/large.txt
tail -n 8 /tmp/large.txt
dart run tool/pack_workspace.dart lib \
  --include-full=core/providers/settings_provider.dart --out=/tmp/fixed.txt
```

On the follow-up snapshot, the 200K budget included 87 files. The default budget with the selected file included content from 1,545 files. These counts come from local packing runs, not two model calls.

The packer sorts paths, skips binary and oversized files, and shortens long text by keeping the beginning and end. The `# not packed` section lists counts and up to 40 example paths per reason, subject to space. The repeatable `--include-full` option takes a path relative to the target directory. Selected text files up to 1 MiB bypass shortening but still count against the total budget. The command fails if a selected file does not fit. The CLI writes text; it does not call the API.

## Using SubQ Savant

Savant has a 4M-token context window. SuperApp talks to it as a standard
OpenAI-compatible provider.

1. Get a key at `console.subq.ai`.
2. In SuperApp: Settings, Providers, add a provider named **SubQ**.
3. The base URL fills itself in as `https://api.subq.ai/v1`. Paste the key.
4. Pick `subq-savant-1.4`.

For the demo, I sent the packed text and questions together to `https://api.subq.ai/v1/chat/completions` using `subq-savant-1.4`. To try the same check, include the contents of `/tmp/large.txt` in the request and ask:

> Which class packs a directory into a prompt? What is its default token budget? Which provider points to api.subq.ai? Cite paths and write NOT FOUND if the text lacks the answer.

Compare the reply with the skipped paths and the original files.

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
