import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'sherpa_model_manager.dart';

/// Runs local sherpa-onnx recognition without retaining native recognizers
/// between recordings. Keeping the complete native lifecycle inside the
/// worker isolate also keeps model loading and decoding off the UI isolate.
final class SherpaAsrService {
  SherpaAsrService({SherpaModelManager? modelManager, this.numThreads = 2})
    : modelManager = modelManager ?? SherpaModelManager() {
    if (numThreads <= 0) {
      throw ArgumentError.value(numThreads, 'numThreads', 'Must be positive');
    }
  }

  final SherpaModelManager modelManager;
  final int numThreads;

  Future<String> transcribePcm16({
    required String modelId,
    required Uint8List pcm16,
    required int sampleRate,
    String language = 'auto',
    Directory? modelDirectory,
    String? modelDirectoryPath,
  }) async {
    if (sampleRate <= 0) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'Must be positive');
    }
    if (pcm16.length.isOdd) {
      throw const FormatException('PCM16 data must contain complete samples');
    }
    if (pcm16.isEmpty) return '';
    final speechPcm16 = preparePcm16ForRecognition(
      pcm16,
      sampleRate: sampleRate,
    );
    // Offline recognizers can hallucinate short phrases from silence or a
    // brief burst of room noise. Do not load the model unless there is enough
    // sustained speech-like energy to decode.
    if (speechPcm16 == null) return '';
    final request = await _requestFor(
      modelId: modelId,
      pcm16: speechPcm16,
      sampleRate: sampleRate,
      language: language,
      modelDirectory: modelDirectory,
      modelDirectoryPath: modelDirectoryPath,
    );
    final text = await _SherpaWorker.transcribe(request);
    return modelManager.modelById(modelId).emitsUppercaseOnly
        ? sentenceCase(text)
        : text;
  }

  /// Renders uppercase-only output as prose: one capital at the start of the
  /// utterance and one closing full stop.
  ///
  /// It invents nothing — a vocabulary that has no lowercase letters and no
  /// punctuation cannot tell us where the commas were, so none are added.
  static String sentenceCase(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return trimmed;
    final lower = trimmed.toLowerCase();
    final body = lower[0].toUpperCase() + lower.substring(1);
    return _terminators.contains(body[body.length - 1]) ? body : '$body.';
  }

  static const String _terminators = '.!?…:;';

  /// Builds the native recognizer before the first utterance.
  ///
  /// That build costs roughly three seconds on a phone (an ONNX session over a
  /// ~71 MB encoder), while decoding the sentence itself costs tens of
  /// milliseconds. Warming up when the interpreter opens moves the cost off the
  /// first translation.
  Future<void> warmUp({
    required String modelId,
    int sampleRate = 16000,
    String language = 'auto',
    Directory? modelDirectory,
    String? modelDirectoryPath,
  }) async {
    final request = await _requestFor(
      modelId: modelId,
      pcm16: Uint8List(0),
      sampleRate: sampleRate,
      language: language,
      modelDirectory: modelDirectory,
      modelDirectoryPath: modelDirectoryPath,
    );
    await _SherpaWorker.warm(request);
  }

  Future<_SherpaRecognitionRequest> _requestFor({
    required String modelId,
    required Uint8List pcm16,
    required int sampleRate,
    required String language,
    Directory? modelDirectory,
    String? modelDirectoryPath,
  }) async {
    final configuredDirectoryPath = modelDirectoryPath?.trim();
    final hasConfiguredDirectoryPath =
        configuredDirectoryPath != null && configuredDirectoryPath.isNotEmpty;
    if (modelDirectory != null && hasConfiguredDirectoryPath) {
      throw ArgumentError(
        'Provide either modelDirectory or modelDirectoryPath, not both',
      );
    }

    final model = modelManager.modelById(modelId);
    final directory =
        modelDirectory ??
        (!hasConfiguredDirectoryPath
            ? await modelManager.modelDirectory(modelId)
            : Directory(configuredDirectoryPath));
    if (!await modelManager.validateModelDirectory(model, directory)) {
      throw StateError('Sherpa-onnx model is not installed: $modelId');
    }

    return _SherpaRecognitionRequest(
      architecture: model.architecture,
      directoryPath: directory.path,
      pcm16: pcm16,
      sampleRate: sampleRate,
      language: language.trim().isEmpty ? 'auto' : language.trim(),
      numThreads: numThreads,
      modelFile: model.modelFile,
      tokensFile: model.tokensFile,
      encoderFile: model.encoderFile,
      decoderFile: model.decoderFile,
      joinerFile: model.joinerFile,
    );
  }

  static Float32List pcm16ToFloat32(Uint8List pcm16) {
    if (pcm16.length.isOdd) {
      throw const FormatException('PCM16 data must contain complete samples');
    }
    final data = ByteData.sublistView(pcm16);
    final samples = Float32List(pcm16.length ~/ 2);
    for (var index = 0; index < samples.length; index++) {
      samples[index] =
          data.getInt16(index * 2, Endian.little).toDouble() / 32768.0;
    }
    return samples;
  }

  /// Rejects silence/very short captures and trims quiet edges before native
  /// decoding. The detector intentionally uses a conservative energy gate,
  /// not a language-specific VAD, so it works for every bundled model.
  static Uint8List? preparePcm16ForRecognition(
    Uint8List pcm16, {
    required int sampleRate,
  }) {
    if (sampleRate <= 0) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'Must be positive');
    }
    if (pcm16.length.isOdd) {
      throw const FormatException('PCM16 data must contain complete samples');
    }

    final sampleCount = pcm16.length ~/ 2;
    final minimumSamples = (sampleRate * 0.30).round();
    if (sampleCount < minimumSamples) return null;

    final data = ByteData.sublistView(pcm16);
    final frameSamples = math.max(1, sampleRate ~/ 50); // 20 ms
    final frameRms = <double>[];
    for (var start = 0; start < sampleCount; start += frameSamples) {
      final end = math.min(start + frameSamples, sampleCount);
      var sumSquares = 0.0;
      for (var index = start; index < end; index++) {
        final value = data.getInt16(index * 2, Endian.little) / 32768.0;
        sumSquares += value * value;
      }
      frameRms.add(math.sqrt(sumSquares / (end - start)));
    }

    final sortedRms = List<double>.of(frameRms)..sort();
    final noiseFloor = sortedRms[(sortedRms.length * 0.2).floor()];
    final activeThreshold = math.min(math.max(noiseFloor * 2.5, 0.004), 0.025);
    final peakRms = sortedRms.last;
    if (peakRms < math.max(0.006, noiseFloor * 1.35)) return null;

    var activeFrames = 0;
    var consecutiveActiveFrames = 0;
    var longestActiveRun = 0;
    var firstActive = -1;
    var lastActive = -1;
    for (var index = 0; index < frameRms.length; index++) {
      if (frameRms[index] < activeThreshold) {
        consecutiveActiveFrames = 0;
        continue;
      }
      activeFrames++;
      consecutiveActiveFrames++;
      longestActiveRun = math.max(longestActiveRun, consecutiveActiveFrames);
      firstActive = firstActive < 0 ? index : firstActive;
      lastActive = index;
    }
    // Total energy plus a short continuous run reject taps and scattered
    // keyboard noise while preserving ordinary short words.
    if (activeFrames < 8 || longestActiveRun < 5 || firstActive < 0) {
      return null;
    }

    final paddingSamples = (sampleRate * 0.20).round();
    final startSample = math.max(
      0,
      firstActive * frameSamples - paddingSamples,
    );
    final endSample = math.min(
      sampleCount,
      (lastActive + 1) * frameSamples + paddingSamples,
    );
    return Uint8List.fromList(
      Uint8List.sublistView(pcm16, startSample * 2, endSample * 2),
    );
  }
}

typedef SherpaOnnxAsrService = SherpaAsrService;

final class _SherpaRecognitionRequest {
  const _SherpaRecognitionRequest({
    required this.architecture,
    required this.directoryPath,
    required this.pcm16,
    required this.sampleRate,
    required this.language,
    required this.numThreads,
    required this.modelFile,
    required this.tokensFile,
    required this.encoderFile,
    required this.decoderFile,
    required this.joinerFile,
  });

  final SherpaModelArchitecture architecture;
  final String directoryPath;
  final Uint8List pcm16;
  final int sampleRate;
  final String language;
  final int numThreads;
  final String? modelFile;
  final String tokensFile;
  final String? encoderFile;
  final String? decoderFile;
  final String? joinerFile;
}

/// The native recognizer for one model configuration, kept alive between
/// utterances.
///
/// Creating an `OfflineRecognizer` means building a fresh ONNX session for a
/// ~71 MB encoder: measured at ~3.2 s per call on a Galaxy S23, against an RTF
/// of ~0.03 for the decode itself. Paying that on every sentence is what makes
/// a per-utterance interpreter feel broken, so the worker below holds the
/// recognizer and only rebuilds it when the model, directory or thread count
/// changes.
final class _CachedRecognizer {
  _CachedRecognizer(this.key, this.recognizer);

  final String key;
  final Object recognizer;

  void free() {
    switch (recognizer) {
      case final sherpa.OfflineRecognizer offline:
        offline.free();
      case final sherpa.OnlineRecognizer online:
        online.free();
    }
  }
}

String _recognizerKey(_SherpaRecognitionRequest request) {
  final language = request.architecture == SherpaModelArchitecture.senseVoice
      ? request.language
      : '';
  return [
    request.architecture.name,
    request.directoryPath,
    request.numThreads.toString(),
    language,
  ].join('|');
}

_CachedRecognizer _buildRecognizer(_SherpaRecognitionRequest request) {
  final key = _recognizerKey(request);
  final recognizer = switch (request.architecture) {
    SherpaModelArchitecture.paraformer => _buildParaformer(request),
    SherpaModelArchitecture.senseVoice => _buildSenseVoice(request),
    SherpaModelArchitecture.offlineTransducer => _buildOfflineTransducer(
      request,
    ),
    SherpaModelArchitecture.streamingZipformer => _buildZipformer(request),
  };
  return _CachedRecognizer(key, recognizer);
}

String _decode(
  _CachedRecognizer cached,
  _SherpaRecognitionRequest request,
  Float32List samples,
) {
  return switch (cached.recognizer) {
    final sherpa.OfflineRecognizer recognizer => _decodeOffline(
      recognizer,
      request,
      samples,
    ),
    final sherpa.OnlineRecognizer recognizer => _decodeOnline(
      recognizer,
      request,
      samples,
    ),
    _ => throw StateError('Unsupported recognizer: ${cached.recognizer}'),
  };
}

String _decodeOffline(
  sherpa.OfflineRecognizer recognizer,
  _SherpaRecognitionRequest request,
  Float32List samples,
) {
  final stream = recognizer.createStream();
  try {
    stream.acceptWaveform(samples: samples, sampleRate: request.sampleRate);
    recognizer.decode(stream);
    return recognizer.getResult(stream).text.trim();
  } finally {
    stream.free();
  }
}

String _decodeOnline(
  sherpa.OnlineRecognizer recognizer,
  _SherpaRecognitionRequest request,
  Float32List samples,
) {
  final stream = recognizer.createStream();
  try {
    final chunkSize = (request.sampleRate ~/ 10).clamp(1, samples.length);
    for (var offset = 0; offset < samples.length; offset += chunkSize) {
      final end = (offset + chunkSize).clamp(0, samples.length);
      stream.acceptWaveform(
        samples: Float32List.sublistView(samples, offset, end),
        sampleRate: request.sampleRate,
      );
      while (recognizer.isReady(stream)) {
        recognizer.decode(stream);
      }
    }
    // Streaming transducers need trailing silence to emit their last tokens.
    stream.acceptWaveform(
      samples: Float32List(request.sampleRate ~/ 2),
      sampleRate: request.sampleRate,
    );
    stream.inputFinished();
    while (recognizer.isReady(stream)) {
      recognizer.decode(stream);
    }
    return recognizer.getResult(stream).text.trim();
  } finally {
    stream.free();
  }
}

/// One long-lived isolate that owns the native recognizer.
final class _SherpaWorker {
  _SherpaWorker._(this._isolate, this._commands, this._exit);

  /// How long the recognizer may sit unused before its weights are freed.
  static const Duration idleTimeout = Duration(seconds: 90);

  static _SherpaWorker? _instance;
  static Future<_SherpaWorker>? _starting;
  static Timer? _idleTimer;

  final Isolate _isolate;
  final SendPort _commands;
  final ReceivePort _exit;

  static Future<String> transcribe(_SherpaRecognitionRequest request) =>
      _send(request, decode: true);

  /// Builds the recognizer without decoding anything.
  static Future<void> warm(_SherpaRecognitionRequest request) =>
      _send(request, decode: false);

  static Future<String> _send(
    _SherpaRecognitionRequest request, {
    required bool decode,
  }) async {
    final worker = await _acquire();
    _idleTimer?.cancel();
    _idleTimer = Timer(idleTimeout, close);
    final reply = ReceivePort();
    try {
      worker._commands.send(<Object?>[request, reply.sendPort, decode]);
      final message = await reply.first;
      if (message is! List<Object?>) {
        throw StateError('Sherpa worker returned ${message.runtimeType}');
      }
      final error = message[1];
      if (error != null) throw StateError('$error');
      return (message[0] as String?) ?? '';
    } finally {
      reply.close();
    }
  }

  static Future<_SherpaWorker> _acquire() async {
    final existing = _instance;
    if (existing != null) return existing;
    return _starting ??= _spawn().whenComplete(() => _starting = null);
  }

  static Future<_SherpaWorker> _spawn() async {
    final ready = ReceivePort();
    final exit = ReceivePort();
    final isolate = await Isolate.spawn(
      _workerMain,
      ready.sendPort,
      onExit: exit.sendPort,
      debugName: 'sherpa-asr',
      errorsAreFatal: false,
    );
    final commands = await ready.first as SendPort;
    ready.close();
    final worker = _SherpaWorker._(isolate, commands, exit);
    _instance = worker;
    exit.listen((_) {
      if (identical(_instance, worker)) _instance = null;
    });
    return worker;
  }

  static Future<void> close() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final worker = _instance;
    _instance = null;
    if (worker == null) return;
    worker._exit.close();
    worker._isolate.kill(priority: Isolate.immediate);
  }
}

Future<void> _workerMain(SendPort ready) async {
  sherpa.initBindings();
  final commands = ReceivePort();
  ready.send(commands.sendPort);
  _CachedRecognizer? cached;
  try {
    await for (final message in commands) {
      if (message is! List<Object?>) continue;
      final request = message[0]! as _SherpaRecognitionRequest;
      final reply = message[1]! as SendPort;
      final decode = message.length > 2 && message[2] == true;
      try {
        final key = _recognizerKey(request);
        if (cached == null || cached.key != key) {
          cached?.free();
          cached = _buildRecognizer(request);
        }
        if (!decode) {
          reply.send(<Object?>['', null]);
          continue;
        }
        reply.send(<Object?>[
          _decode(
            cached,
            request,
            SherpaAsrService.pcm16ToFloat32(request.pcm16),
          ),
          null,
        ]);
      } catch (error) {
        reply.send(<Object?>[null, '$error']);
      }
    }
  } finally {
    cached?.free();
    commands.close();
  }
}

sherpa.OfflineRecognizer _buildParaformer(_SherpaRecognitionRequest request) {
  final modelPath = _requiredModelPath(
    request.directoryPath,
    request.modelFile,
    'Paraformer model',
  );
  return sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        paraformer: sherpa.OfflineParaformerModelConfig(model: modelPath),
        tokens: p.join(request.directoryPath, request.tokensFile),
        numThreads: request.numThreads,
        debug: false,
        modelType: 'paraformer',
      ),
    ),
  );
}

sherpa.OfflineRecognizer _buildSenseVoice(_SherpaRecognitionRequest request) {
  final modelPath = _requiredModelPath(
    request.directoryPath,
    request.modelFile,
    'SenseVoice model',
  );
  return sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        senseVoice: sherpa.OfflineSenseVoiceModelConfig(
          model: modelPath,
          language: request.language,
          useInverseTextNormalization: true,
        ),
        tokens: p.join(request.directoryPath, request.tokensFile),
        numThreads: request.numThreads,
        debug: false,
      ),
    ),
  );
}

/// Whole-utterance zipformer2 transducer (Gipformer and friends).
///
/// No `modelType` is passed on purpose: the export carries
/// `model_type=zipformer2` in its ONNX metadata, which the bundled runtime does
/// not accept as a config value but does read from the file when asked to sniff.
sherpa.OfflineRecognizer _buildOfflineTransducer(
  _SherpaRecognitionRequest request,
) {
  return sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        transducer: sherpa.OfflineTransducerModelConfig(
          encoder: _requiredModelPath(
            request.directoryPath,
            request.encoderFile,
            'Transducer encoder',
          ),
          decoder: _requiredModelPath(
            request.directoryPath,
            request.decoderFile,
            'Transducer decoder',
          ),
          joiner: _requiredModelPath(
            request.directoryPath,
            request.joinerFile,
            'Transducer joiner',
          ),
        ),
        tokens: p.join(request.directoryPath, request.tokensFile),
        numThreads: request.numThreads,
        debug: false,
      ),
    ),
  );
}

sherpa.OnlineRecognizer _buildZipformer(_SherpaRecognitionRequest request) {
  return sherpa.OnlineRecognizer(
    sherpa.OnlineRecognizerConfig(
      model: sherpa.OnlineModelConfig(
        transducer: sherpa.OnlineTransducerModelConfig(
          encoder: _requiredModelPath(
            request.directoryPath,
            request.encoderFile,
            'Zipformer encoder',
          ),
          decoder: _requiredModelPath(
            request.directoryPath,
            request.decoderFile,
            'Zipformer decoder',
          ),
          joiner: _requiredModelPath(
            request.directoryPath,
            request.joinerFile,
            'Zipformer joiner',
          ),
        ),
        tokens: p.join(request.directoryPath, request.tokensFile),
        numThreads: request.numThreads,
        debug: false,
      ),
      enableEndpoint: false,
    ),
  );
}

String _requiredModelPath(
  String directoryPath,
  String? relativePath,
  String label,
) {
  if (relativePath == null || relativePath.isEmpty) {
    throw StateError('$label file is not configured');
  }
  return p.join(directoryPath, relativePath);
}
