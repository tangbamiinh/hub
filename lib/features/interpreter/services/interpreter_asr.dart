import 'dart:typed_data';

import '../../../core/services/asr/asr_audio_capture.dart';
import '../../../core/services/asr/asr_service_options.dart';
import '../../../core/services/asr/cloud_asr_service.dart';
import '../../../core/services/asr/sherpa_asr_service.dart';
import 'interpreter_languages.dart';

/// Everything the interpreter needs from a recognizer, and nothing else.
///
/// The dictation provider (`AsrProvider`) owns a user-facing session: a start
/// button, one clip, one result. The interpreter needs the opposite shape --
/// many short clips, back to back, for as long as the screen is open -- so it
/// drives the same two backends directly instead of fighting that session.
class InterpreterRecognizer {
  InterpreterRecognizer({
    required this.sampleRate,
    required this.transcribe,
    this.dispose,
  });

  final int sampleRate;
  final Future<String> Function(Uint8List pcm16) transcribe;
  final Future<void> Function()? dispose;

  /// Builds the recognizer for the ASR service the user already configured.
  ///
  /// The system recognizer is deliberately refused: it is a platform intent
  /// that returns text for a whole recording session, so there is no way to
  /// hand it a 4-second segment and no way to run it continuously.
  ///
  /// [pool] is the language pool from the interpreter page. A single-language
  /// pool is pushed into the request (providers take one language happily); a
  /// wider pool keeps the provider's own detection and is enforced afterwards
  /// by script, which is the only lever that exists on every backend.
  static InterpreterRecognizer from(
    AsrServiceOptions options, {
    List<String> pool = InterpreterLanguagePool.defaults,
  }) {
    var effective = options;
    if (pool.length == 1) {
      final code = providerLanguageCode(options, pool.first);
      if (code != null) effective = withLanguage(options, code);
    }
    final recognizer = _build(effective);
    return InterpreterRecognizer(
      sampleRate: recognizer.sampleRate,
      transcribe: (pcm16) async {
        final text = await recognizer.transcribe(pcm16);
        if (!poolAccepts(pool, text)) return '';
        return text;
      },
      dispose: recognizer.dispose,
    );
  }

  static InterpreterRecognizer _build(AsrServiceOptions options) {
    switch (options) {
      case SherpaOnnxAsrOptions():
        final sherpa = SherpaAsrService();
        return InterpreterRecognizer(
          sampleRate: options.sampleRate,
          transcribe: (pcm16) => sherpa.transcribePcm16(
            modelId: options.modelId,
            pcm16: pcm16,
            sampleRate: options.sampleRate,
            language: options.language,
            modelDirectoryPath: options.modelDirectory.trim().isEmpty
                ? null
                : options.modelDirectory,
          ),
        );
      case SystemAsrOptions():
        throw const InterpreterRecognizerUnsupported(
          'The system recognizer cannot translate continuously. Pick a Sherpa '
          'or cloud ASR service in Settings → Speech.',
        );
      default:
        final cloud = CloudAsrService();
        return InterpreterRecognizer(
          sampleRate: _sampleRateOf(options),
          transcribe: (pcm16) async {
            final session = await cloud.startSession(options);
            try {
              await session.addPcm16(pcm16);
              return await session.finish();
            } catch (_) {
              await session.cancel();
              rethrow;
            }
          },
        );
    }
  }

  static int _sampleRateOf(AsrServiceOptions options) => switch (options) {
    SherpaOnnxAsrOptions() => options.sampleRate,
    OpenAiRealtimeAsrOptions() => options.sampleRate,
    AudioTranscriptionAsrOptions() => options.sampleRate,
    DashScopeAsrOptions() => options.sampleRate,
    QwenAudioAsrOptions() => options.sampleRate,
    MimoAsrOptions() => options.sampleRate,
    StepAsrOptions() => options.sampleRate,
    VolcengineAsrOptions() => 16000,
    _ => 16000,
  };
}

class InterpreterRecognizerUnsupported implements Exception {
  const InterpreterRecognizerUnsupported(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The recorder the interpreter holds open for the whole session.
class InterpreterMicrophone {
  InterpreterMicrophone({
    AsrAudioCapture? capture,
    bool communicationSource = false,
  }) : _capture =
           capture ??
           RecordAsrAudioCapture(communicationSource: communicationSource);

  final AsrAudioCapture _capture;

  Future<Stream<Uint8List>> open(int sampleRate) async {
    if (!await _capture.hasPermission()) {
      throw const InterpreterRecognizerUnsupported(
        'Microphone permission is required to translate speech.',
      );
    }
    return _capture.start(sampleRate: sampleRate);
  }

  Future<void> close() => _capture.stop();

  Future<void> dispose() => _capture.dispose();
}
