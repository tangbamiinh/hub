# Gipformer 1.5 68M RNNT as an on-device ASR for the interpreter

Research note for `g-group-ai-lab/gipformer1.5-68M-rnnt`. Everything below was
measured on this machine with the **same sherpa-onnx runtime the app already
ships**, not from the model card.

## What the model actually is

| Field | Value |
|---|---|
| Architecture | non-streaming **zipformer2 transducer** (RNNT), icefall export |
| ONNX metadata | `model_type=zipformer2`, `context_size=2`, `joiner_dim=512`, `vocab_size=2000` |
| Opset / IR | ai.onnx **13**, IR **7** (old, widely supported) |
| Params | 68.6 M |
| Input | 16 kHz mono, 80-dim fbank |
| Vocabulary | 2000 BPE pieces (`tokens.txt`, `▁`-prefixed, **uppercase**) |
| Files (int8) | `encoder.int8.onnx` 70.9 MB, `decoder.int8.onnx` 1.3 MB, `joiner.int8.onnx` 1.0 MB, `tokens.txt` 26 KB → **73 MB** |
| Files (fp32) | encoder 261 MB — not viable on mobile |
| Licence | MIT (redistribution fine) |

`config.json` says `"onnx": { "library": "sherpa-onnx" }`, and the export carries
the standard sherpa-onnx metadata, so no custom runtime is needed.

## Compatibility: proven on the exact runtime the app bundles

The app already ships `sherpa_onnx` **1.12.20** for Android (arm64 `libsherpa-onnx-c-api.so`
+ `libonnxruntime.so`). I loaded the model through that same C API (macOS dylibs
of 1.12.20, ONNX Runtime 1.17.1) with a throwaway Dart probe:

```
text:  CHO TÔI ĐẶT MỘT BÀN BỐN NGƯỜI LÚC BẢY GIỜ TỐI NAY
duration 3.31s  decode 41ms  rtf 0.013

text:  XIN CHÀO TÔI MUỐN ĐẶT MỘT BÀN CHO BỐN NGƯỜI VÀO LÚC BẢY GIỜ TỐI NAY
       NẾU CÓ THỂ HÃY SẮP XẾP CHỖ GẦN CỬA SỔ VÌ CHÚNG TÔI ĐI CÙNG MỘT EM BỚI
       CẢM ƠN BẠN RẤT NHIỀU
duration 12.60s  decode 162ms  rtf 0.013
```

- The 3.31 s clip is transcribed **exactly** (reference: “cho tôi đặt một bàn bốn
  người lúc bảy giờ tối nay”).
- The 12.6 s clip has **one word wrong** (“bé” → “BỚI”) out of ~30.
- RTF **0.013** at 2 threads on Apple Silicon; linear in duration.
- Note the runtime logs `Invalid model_type: zipformer2 ... Trying to load the
  model to get its type` — so leave `modelType` empty and let sherpa sniff the
  file instead of passing a string 1.12.20 does not know.
- Peak RSS of the Dart-JIT probe: 903 MB. That number is dominated by the JIT
  and FFI scaffolding; on Android AOT expect a fraction. Unmeasured on device.

Comparison on the same Vietnamese clip with the current network provider
(Groq/Whisper): same words, but lowercase with punctuation, per-request cost,
network latency, and language guessing that already produced a wrong “EN”
detection on 3–7 s chunks. This model cannot guess wrong: **it only speaks Vietnamese.**

## The catch: it is Vietnamese-only, and it says so loudly

Feeding English audio through it returns garbage — a 2 s English clip came back
as `FTABLE FOR FORE SEVEN PLAYS`. There is no language token, no detection, no
graceful degradation. Consequences for the app:

- It may only be selected while the heard-language pool is exactly `vi`.
- The interpreter's pool gate must stop advertising `en`/`zh` for sherpa once this
  model is chosen (`providerLanguageCode`), and `poolableLanguages` must return
  `['vi']` for it — today it returns `['zh','en']` for every sherpa model.
- Output is **uppercase with no punctuation** (the model was trained on
  normalised text). Show it lowercased, and let the translation prompt do the
  rest; do not try to re-punctuate.

## Three ways to integrate

### A. Local sherpa-onnx model in the existing catalogue — recommended

The app already has the whole lane: `SherpaModelCatalog` → download → extract →
`SherpaAsrService` → `OfflineRecognizer` in an isolate. What is missing is one
architecture and one download shape.

1. `SherpaModelArchitecture.offlineTransducer` + `_recognizeOfflineTransducer()` in
   `sherpa_asr_service.dart` (~35 lines) using
   `OfflineModelConfig(transducer: OfflineTransducerModelConfig(encoder/decoder/joiner))`
   — the Dart API for it already exists in `sherpa_onnx` 1.12.20.
2. A catalogue entry with `encoder.int8.onnx` / `decoder.int8.onnx` /
   `joiner.int8.onnx` / `tokens.txt`.
3. A download path for **loose files**. Today the manager only knows
   `.tar.bz2` archives with an `archiveRoot`; HF serves the four files
   individually (`https://huggingface.co/<repo>/resolve/main/<file>`, Range-capable).
   Add `files: Map<String, Uri>` to `SherpaModelDefinition` and one branch in
   `download()` (~70 lines, reuses the existing progress/cancel plumbing). The
   alternative — repacking a tar.bz2 and hosting it ourselves — needs zero code
   but puts a 73 MB artifact under our maintenance.
4. Language capability: `providerLanguageCode` returns `vi` for this model,
   `en`/`zh` for the bundled zh/en bundles, and `poolableLanguages` follows.
5. Interpreter: nothing to change — chunks are 3–7 s and offline decoding of a
   whole chunk is exactly the model's contract. Latency added per turn ≈ decode
   time (single digits to low tens of ms on desktop; phone unmeasured).

Effort: ~1 day including tests and a device pass; no new dependencies, no
network at recognition time, no API key.

### B. Server-side behind an HTTP ASR provider

Run the same ONNX on a GPU host (or sherpa-onnx's Python server) and expose it as
an OpenAI-compatible `/v1/audio/transcriptions`. The app already has
`AudioTranscriptionAsrOptions`, so this is configuration, not code. Better for
long audio and shared use, worse for the phone-in-a-restaurant case: it needs
network, and the interpreter uploads a clip per sentence.

### C. Bundle it in the APK

+73 MB on every install (69 MB → ~142 MB) for zero-setup offline Vietnamese. Do
this only if Vietnamese is the primary audience; the catalogue download in (A)
gets the same result without the size cost.

## Measured on a Galaxy S23 (arm64, release APK)

| | |
|---|---|
| first utterance | 3.0–3.4 s for 3.7–13.4 s of audio |
| later utterances, same model | **54–151 ms** (RTF 0.023–0.033) |
| peak RSS, recognizer loaded | ~700–970 MB with the Flutter engine |

The first number is **not** decoding: building an `OfflineRecognizer` creates a
fresh ONNX session for a 71 MB encoder and costs ~3.2 s on this phone. Decoding
itself is ~28 ms per second of audio. So the recognizer is kept alive in a worker
isolate, keyed by model/directory/threads, and freed after 90 s idle; the first
utterance after launch or a model change pays the session build, everything after
it is essentially free.

## Capture source

The interpreter opened the microphone as `VOICE_COMMUNICATION` so capture follows
the chosen input route. On a phone that is fine; with a talker at normal distance
it is not, because call-mode suppression treats their voice as background noise —
the same clip decoded as noise in call mode and word-for-word in
`VOICE_RECOGNITION`, and recognition mode did not pick up the app's own spoken
reply, so the half-duplex loop still works.

## Risks and open questions

- **Memory.** ~0.7 GB resident with the model loaded is acceptable on a flagship
  and tight on a 4 GB device; the idle timeout exists for that reason.
- **Cold start.** The first sentence of a session still costs ~3 s before the
  recognizer exists. Pre-warming when the interpreter screen opens would hide it.
- **No streaming partials.** This is a non-streaming export; the interpreter
  already works in whole chunks, but nothing here can power a “live caption”
  view. A streaming zipformer would be a separate model.
- **HF availability.** Pulling from `huggingface.co` in mainland China may need a
  mirror; the catalogue entry should take a base URI so a mirror can be swapped in.
- **Numbers, acronyms, named entities** — the model emits spoken-form Vietnamese
  with no ITN; the translation prompt should expect that.
- **One model per language.** If a zh/en local model is also installed, the pool
  must follow the *selected* model, not the provider — the capability is per
  model, not per service.
