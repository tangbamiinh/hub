# The interpreter lane (speech → speech translation)

`lib/features/interpreter/` is the live counterpart of the text translate page: it
takes the microphone, cuts on silence, recognizes each segment with the ASR service
already configured in Settings → Speech, translates it with the configured
translate model, and speaks the result with the configured TTS.

Entry point: the microphone icon in the Translate page's app bar. Nothing is
persisted — a session is a list of turns the user can read while it runs.

## Why it is not built on AsrProvider

`AsrProvider` owns a *dictation* session: one press, one clip, one final transcript,
then the provider is idle again. The interpreter needs the opposite shape — many
short clips back to back — so it drives the same two backends directly:

- Sherpa ONNX → `SherpaAsrService.transcribePcm16` per segment.
- Any cloud service → `CloudAsrService.startSession` + `addPcm16` + `finish` per
  segment. The `CloudAsrSession` interface is uniform across providers, so a
  streaming WebSocket backend (Volcengine, Qwen-Audio realtime) and a batch HTTP
  backend (Groq, OpenAI transcriptions) both work without special cases.
- The **system** recognizer is refused: it is a platform intent for a whole
  recording, not a segment API, and it cannot run continuously.

## Segmentation

Energy VAD in `InterpreterEngine`, 20 ms chunks at the service's sample rate:

| Knob | Default | Why |
|---|---|---|
| `silenceHold` | 480 ms | a real pause ends the segment |
| `softPause` | 220 ms | a breath ends it **once** `segmentTarget` of speech has piled up |
| `segmentTarget` | 4.5 s | roughly one spoken sentence plus a clause |
| `maxUtterance` | 7 s | hard ceiling, enforced *while talking*, pauses or not |
| `minSpeech` | 280 ms | a door click must not open a turn |
| `preRoll` | 320 ms | keeps the first phoneme, which is below the energy gate |
| `speechThreshold` | 0.012 | absolute floor; the real gate is `noiseFloor × 3.2` |

Continuous speech is the hard case: someone reading a paragraph never leaves
480 ms of quiet, so a single-pause rule runs every chunk to the ceiling — with an
18 s ceiling the listener waits 18 s for one block. Three tiers fix that: a real
pause at any length, a short breath once 4.5 s has accumulated, and the 7 s
ceiling for speech with no dip at all.

Silence is judged **relative** to the recent speech level (`≥ 30 %` of it), not
only against an absolute floor: an air conditioner sits above any fixed gate, and
with an absolute gate alone a noisy room has no pauses at all — the chunking knob
silently stops working exactly where it is needed. The noise floor still only
learns from silence; learning it from speech would drag the threshold up during a
long sentence and cut the speaker off.

## Half-duplex, deliberately

The phone's speaker is far louder at the microphone than the person being
translated. While the TTS plays, incoming audio is dropped and the segment state is
reset; after playback an `echoTail` (260 ms) of silence is discarded as well. This
is why the feature behaves like a walkie-talkie rather than a full-duplex
interpreter: proper barge-in needs acoustic echo cancellation, which the recorder
does not provide (`echoCancel: false` in `RecordAsrAudioCapture`).

## The recorder dies when the reply is spoken

On Android the TTS player takes audio focus; when it finishes, the recorder does
not reliably get it back. The session stays `listening` and looks healthy while
`AudioRecord` delivers nothing — the first on-device session only produced one
turn, and every later sentence vanished without an error.

The engine therefore treats capture as disposable: after every spoken reply it
cancels the subscription, closes the recorder and opens a new one
(`_rearmMicrophone`), and a watchdog reopens it again if no chunk arrives within
`microphoneWatchdog` (4 s). A live recorder delivers silence too, so *no chunks*
is the only reliable signal that the stream is gone. Segmentation state is reset
on rearm — a half-captured sentence whose stream died has no owner.

Two consequences worth knowing: a recognition or translation failure does not
change the phase, so the error text has to win over the phase label in the status
bar (otherwise a broken backend looks exactly like a silent room), and unit tests
need a **broadcast** PCM controller because the engine listens more than once.

## Alternating languages

`autoSwap` (on by default) swaps the pair after every translated sentence, so a
two-person conversation can pass the phone back and forth. The engine owns the swap;
the page only mirrors it for the chips.

## Context carrying

Each translation is a single user message built from `settings.translatePrompt`,
so without help every sentence stands alone: a name mis-recognised in turn 2 is
not corrected by turn 1, and terminology drifts across a long meeting.

`InterpreterEngine.contextTurns` (3) hands the finished turns to the translator
as a **system** message and keeps the user message untouched:

```
<recent_turns>
English: book a table for four
Vietnamese: đặt bàn cho bốn người
</recent_turns>
```

- A system message, not extra text in the prompt: the default translate prompt
  ends in "translate the `<source_text>` section", so anything else placed there
  risks being translated as content.
- Both directions are kept. In an alternating two-way session the previous turn
  is the opposite pair, and seeing what was just said in both languages is what
  keeps names and pronouns stable when the pair swaps back.
- Failed and still-translating turns are skipped; context is dropped oldest
  first once `contextCharacters` (800) is exceeded, so one long sentence cannot
  inflate every later prompt.
- The "Earlier turns" toggle on the page turns it off — useful when comparing
  output or when the model starts echoing the context.

## The heard-language pool

Three languages matter here -- English, Vietnamese, Chinese -- and the ASR
providers mostly refuse to be told so. Measured against each service the app
ships (checked against the vendors' own reference docs, 2026-12):

| Service | Field | Accepts | en | vi | zh |
|---|---|---|---|---|---|
| Groq / OpenAI Whisper | `language` | one ISO-639-1 | yes | yes | yes |
| Mistral Voxtral | `language` | one ISO-639-1 | yes | yes | yes |
| ElevenLabs Scribe | `language_code` + `secondary_language_codes` | list | yes | yes | yes |
| Qwen-Audio-ASR | `language_hints` | list, max 4 | yes | yes | yes |
| DashScope Paraformer | `language_hints` | list | yes | **no** | yes |
| Volcengine streaming | `language` | one code (`zh-CN`) | yes | **no** (batch only) | yes |
| MiMo / StepFun | `language` | one code | yes | **no** | yes |
| Sherpa models in catalog | per-model | one language | yes | **no** | yes |

So a real three-language pool exists only on Qwen-Audio-ASR and, partly, on
ElevenLabs. Everything else is "one language" or "free auto-detection". That
matters because Whisper's language identification is its weakest link on short
clips: the interpreter feeds it 3-7 second segments, exactly where auto-detection
flips a Vietnamese sentence into Chinese.

The pool is therefore enforced in the two places that every service honours:

1. **Pool of one** -> the language is pushed into the request (`language=vi`), so
   the provider stops guessing. This is the setting to use in a monolingual
   meeting.
2. **Script filter** -> a transcript whose writing system is clearly outside the
   pool is dropped before it reaches the translator. Kana and Hangul are checked
   before Han characters, because a Japanese sentence is mostly Han; plain Latin
   is treated as ambiguous and always accepted (unaccented Vietnamese and English
   are indistinguishable without the provider's own choice).

The filter is deliberately conservative: dropping a turn the user wanted is worse
than translating a stray one, so it only fires on a script the pool definitely
does not contain.

The choice is persisted by `InterpreterLanguagePool` and registered in
`BusinessKeyRegistry.localOnlyKeys` -- see the pitfall below.

## Preferences keys must be registered as local-only

The app migrated its settings out of `SharedPreferences` into SQLite
(`BusinessPreferences`), and `BusinessMigrationEngine` deletes every legacy key
whose `BusinessKeyRegistry.classify` is not `localOnly` on each boot. A new key
written straight to `SharedPreferences` therefore looks like it saves, survives a
page reload, and is silently wiped by the next launch -- which is what happened to
the language pool before it was added to `localOnlyKeys`.

## Showing translations only

`Source text` in the toggle strip hides the recognised sentence and its language
label, leaving just the translation -- the card is half as tall, so twice as many
turns fit on screen. The strip itself is icon-only (34x30 targets) because four
labelled toggles wrapped to two rows and pushed the microphone down the screen.

## Auto detect must not swap the pair

The first version swapped source and target after *every* successful reply. With
source on `auto` that meant: Vietnamese in, chip jumps to English, and every
following Vietnamese utterance is then translated English-to-English while being
labelled `EN`. The label was never a detection result -- it was the current value
of the chip.

Two rules replaced it:

- **Auto never rotates the pair.** The chip stays on `Auto detect`; each turn is
  labelled with the language actually heard (`detectTranscriptLanguage`, falling
  back to `auto` when the script is ambiguous).
- **The answer language is chosen per utterance.** In auto mode the language just
  heard is remembered as the counterpart; if the counterpart speaks, the reply
  goes back to the previous language, otherwise the configured target is used.

With an explicit source the pair still rotates, but only when the heard language
is the current target -- i.e. only when the other side actually spoke. Rotating on
every reply made a monolingual meeting translate into itself.

The echo tail is 450 ms rather than 260 ms: Whisper hallucinates a short sentence
("先嚼，先嚼。") out of the 0.3 s of speaker tail it can still hear, and that turn
was showing up as a stray Chinese line right after every spoken reply.

## Routing the session (input and output)

The live screen used to carry four toggles under the microphone. They were
unreachable mid-sentence and they competed with the button that matters, so they
moved to an **Interpreter settings** screen together with the audio route:

| Setting | What it does |
|---|---|
| Microphone | which input the session records from |
| Speaker | which output replies are spoken to |
| Speak translations, Alternate languages, Earlier turns, Source text | the four runtime toggles |
| Model thinking | off by default: a translation is a rewrite, and a reasoning pass costs whole seconds per sentence |
| Heard languages | the recognition pool |

Device selection goes through Android's *communication* route
(`AudioManager.setCommunicationDevice`, API 31+): replies play with
`USAGE_VOICE_COMMUNICATION` (set on the TTS player for the duration of the
session) and capture opens as `VOICE_COMMUNICATION`, so both follow the chosen
device. Below Android 12 only the legacy speakerphone flag exists; the settings
screen says so instead of pretending.

The TTS player re-prepares itself for every reply, which drops the audio
attributes, so the context is applied again right before each source is set --
setting it once at session start is silently lost and replies fall back to
`USAGE_MEDIA`.

When the chosen output is a headset (Bluetooth, wired, USB, hearing aid) the echo
tail collapses to **zero**: the speaker can no longer reach the microphone, so
there is nothing to wait out after a reply. On the speaker it stays at 450 ms.

Devices are re-read every time the screen opens; a device that was unplugged in
the meantime falls back to the system default rather than failing the session.

## What this lane does not do yet

- No streaming ASR: recognition starts after the segment ends, so the perceived
  latency is `silenceHold + ASR + MT + TTS first byte`.
- No VAD model (Silero) — energy only, so a loud room or a fan can hold the gate
  open.
- No room mode. The same engine would drive a LiveKit track instead of the local
  microphone if a conference lane is wanted later; the call lane on `voice-spike`
  is the shape that already speaks that protocol.
