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

## What this lane does not do yet

- No streaming ASR: recognition starts after the segment ends, so the perceived
  latency is `silenceHold + ASR + MT + TTS first byte`.
- No VAD model (Silero) — energy only, so a loud room or a fan can hold the gate
  open.
- No room mode. The same engine would drive a LiveKit track instead of the local
  microphone if a conference lane is wanted later; the call lane on `voice-spike`
  is the shape that already speaks that protocol.
