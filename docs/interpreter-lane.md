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
| `silenceHold` | 700 ms | long enough that a clause break is not a sentence break |
| `minSpeech` | 280 ms | a door click must not open a turn |
| `preRoll` | 320 ms | keeps the first phoneme, which is below the energy gate |
| `maxUtterance` | 18 s | bounds recognition latency on a monologue |
| `speechThreshold` | 0.012 | floor; the real gate is `noiseFloor × 3.2`, so a café raises it |

The noise floor only learns from silence. Learning it from speech would drag the
threshold up during a long sentence and cut the speaker off.

## Half-duplex, deliberately

The phone's speaker is far louder at the microphone than the person being
translated. While the TTS plays, incoming audio is dropped and the segment state is
reset; after playback an `echoTail` (260 ms) of silence is discarded as well. This
is why the feature behaves like a walkie-talkie rather than a full-duplex
interpreter: proper barge-in needs acoustic echo cancellation, which the recorder
does not provide (`echoCancel: false` in `RecordAsrAudioCapture`).

## Alternating languages

`autoSwap` (on by default) swaps the pair after every translated sentence, so a
two-person conversation can pass the phone back and forth. The engine owns the swap;
the page only mirrors it for the chips.

## What this lane does not do yet

- No streaming ASR: recognition starts after the segment ends, so the perceived
  latency is `silenceHold + ASR + MT + TTS first byte`.
- No VAD model (Silero) — energy only, so a loud room or a fan can hold the gate
  open.
- No room mode. The same engine would drive a LiveKit track instead of the local
  microphone if a conference lane is wanted later; the call lane on `voice-spike`
  is the shape that already speaks that protocol.
