import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// A microphone boundary the engine can drive without knowing which recorder is
/// behind it.
typedef InterpreterPcmSource = Future<Stream<Uint8List>> Function();

/// One finalized utterance and the translation that belongs to it.
class InterpreterTurn {
  InterpreterTurn({
    required this.id,
    required this.source,
    required this.sourceLanguage,
    required this.targetLanguage,
  });

  final String id;
  final String source;
  final String sourceLanguage;
  final String targetLanguage;

  String target = '';
  String? error;

  bool get isTranslating => error == null && target.isEmpty;
  bool get failed => error != null;
}

enum InterpreterPhase { idle, listening, translating, speaking, failed }

/// Continuous speech-to-speech translation.
///
/// The pipeline is the one every conference translator converges on: capture,
/// cut on silence, recognize the segment, translate it, speak the translation.
/// What makes it usable from a phone is the half-duplex rule below -- the echo
/// of our own voice is far louder than the speaker we are translating for, so
/// the microphone is ignored for as long as the TTS is playing.
///
/// The engine owns no widgets and no providers: capture, recognition,
/// translation and speech all arrive as callbacks, which is what makes the
/// segmentation testable with a byte stream instead of a microphone.
class InterpreterEngine extends ChangeNotifier {
  InterpreterEngine({
    required this.openMicrophone,
    required this.closeMicrophone,
    required this.recognize,
    required this.translate,
    required this.speak,
    this.sampleRate = 16000,
    this.speechThreshold = 0.012,
    this.silenceHold = const Duration(milliseconds: 700),
    this.minSpeech = const Duration(milliseconds: 280),
    this.preRoll = const Duration(milliseconds: 320),
    this.maxUtterance = const Duration(seconds: 18),
    this.echoTail = const Duration(milliseconds: 260),
  });

  final InterpreterPcmSource openMicrophone;
  final Future<void> Function() closeMicrophone;
  final Future<String> Function(Uint8List pcm16) recognize;
  final Stream<String> Function(String text, String targetLanguage) translate;
  final Future<void> Function(String text) speak;

  final int sampleRate;
  final double speechThreshold;
  final Duration silenceHold;
  final Duration minSpeech;
  final Duration preRoll;
  final Duration maxUtterance;
  final Duration echoTail;

  final List<InterpreterTurn> _turns = <InterpreterTurn>[];
  List<InterpreterTurn> get turns => List.unmodifiable(_turns);

  InterpreterPhase _phase = InterpreterPhase.idle;
  InterpreterPhase get phase => _phase;

  String _sourceLanguage = 'auto';
  String get sourceLanguage => _sourceLanguage;
  set sourceLanguage(String value) {
    if (_sourceLanguage == value) return;
    _sourceLanguage = value;
    notifyListeners();
  }

  String _targetLanguage = 'en';
  String get targetLanguage => _targetLanguage;
  set targetLanguage(String value) {
    if (_targetLanguage == value) return;
    _targetLanguage = value;
    notifyListeners();
  }

  /// Swap the pair, so the next speaker gets the answer in the other language.
  bool _autoSwap = true;
  bool get autoSwap => _autoSwap;
  set autoSwap(bool value) {
    if (_autoSwap == value) return;
    _autoSwap = value;
    notifyListeners();
  }

  bool _speakReplies = true;
  bool get speakReplies => _speakReplies;
  set speakReplies(bool value) {
    if (_speakReplies == value) return;
    _speakReplies = value;
    notifyListeners();
  }

  double _level = 0;

  /// Smoothed input level, 0..1, for the microphone meter.
  double get level => _level;

  String? _error;
  String? get error => _error;

  double _noiseFloor = 0.003;
  double get noiseFloor => _noiseFloor;

  StreamSubscription<Uint8List>? _pcm;
  final List<Uint8List> _preRollChunks = <Uint8List>[];
  final BytesBuilder _utterance = BytesBuilder(copy: true);
  bool _inSpeech = false;
  int _speechSamples = 0;
  int _silenceSamples = 0;
  int _speechRunSamples = 0;
  int _echoSamplesLeft = 0;
  bool _finishing = false;
  bool _disposed = false;
  int _turnSeq = 0;
  Future<void> _queue = Future<void>.value();

  bool get isRunning =>
      _phase == InterpreterPhase.listening ||
      _phase == InterpreterPhase.translating ||
      _phase == InterpreterPhase.speaking;

  Future<void> start() async {
    if (isRunning || _disposed) return;
    _error = null;
    _resetSegmentation();
    try {
      final stream = await openMicrophone();
      _pcm = stream.listen(
        _onPcm,
        onError: (Object e) {
          _error = 'microphone: $e';
          _phase = InterpreterPhase.failed;
          _notify();
        },
        cancelOnError: false,
      );
      _phase = InterpreterPhase.listening;
      _notify();
    } catch (e) {
      _error = '$e';
      _phase = InterpreterPhase.failed;
      _notify();
    }
  }

  Future<void> stop() async {
    if (!isRunning) return;
    _finishing = true;
    // Flush the tail of a sentence the speaker was still finishing.
    if (_inSpeech) _emitUtterance();
    await _pcm?.cancel();
    _pcm = null;
    try {
      await closeMicrophone();
    } catch (_) {
      // A recorder that refuses to stop must not keep the screen stuck.
    }
    // A turn in flight may be waiting on a model or a TTS reply; the stop button
    // must not wait for either.
    await _queue.timeout(const Duration(seconds: 2), onTimeout: () {});
    _finishing = false;
    _phase = InterpreterPhase.idle;
    _level = 0;
    _notify();
  }

  void clear() {
    _turns.clear();
    notifyListeners();
  }

  void _resetSegmentation() {
    _preRollChunks.clear();
    _preRollSamples = 0;
    _utterance.clear();
    _inSpeech = false;
    _speechSamples = 0;
    _silenceSamples = 0;
    _speechRunSamples = 0;
    _echoSamplesLeft = 0;
    _level = 0;
  }

  void _onPcm(Uint8List chunk) {
    if (_disposed || chunk.length < 2) return;
    // While our own translation is playing the microphone hears the phone's
    // speaker, not the room. Feeding that into the recognizer is how a
    // translator ends up talking to itself.
    if (_phase == InterpreterPhase.speaking || _echoSamplesLeft > 0) {
      _echoSamplesLeft = math.max(0, _echoSamplesLeft - chunk.length ~/ 2);
      _dropPreRoll();
      _inSpeech = false;
      _speechRunSamples = 0;
      _silenceSamples = 0;
      _utterance.clear();
      return;
    }
    final rms = _rms(chunk);
    _level = _level * 0.6 + math.min(1, rms * 12) * 0.4;
    final speaking = rms >= _threshold;
    final samples = chunk.length ~/ 2;

    if (speaking) {
      _speechRunSamples += samples;
      _silenceSamples = 0;
      if (!_inSpeech) {
        // Require sustained energy, so a door click does not open a turn.
        if (_speechRunSamples >= math.max(1, sampleRate ~/ 50)) {
          _inSpeech = true;
          _speechSamples = _preRollSamples + samples;
          for (final pending in _preRollChunks) {
            _utterance.add(pending);
          }
          _preRollChunks.clear();
          _utterance.add(chunk);
        } else {
          _pushPreRoll(chunk);
        }
      } else {
        _speechSamples += samples;
        _utterance.add(chunk);
      }
    } else {
      _speechRunSamples = 0;
      // Track the room, not the sentence: the floor only learns from silence.
      _noiseFloor = (_noiseFloor * 0.98) + (math.min(rms, 0.05) * 0.02);
      if (_inSpeech) {
        _silenceSamples += samples;
        _utterance.add(chunk);
        if (_silenceSamples >=
                silenceHold.inMicroseconds * sampleRate ~/ 1000000 ||
            _speechSamples + _silenceSamples >=
                maxUtterance.inMicroseconds * sampleRate ~/ 1000000) {
          _emitUtterance();
        }
      } else {
        _pushPreRoll(chunk);
      }
    }
    _notify();
  }

  int _preRollSamples = 0;

  void _pushPreRoll(Uint8List chunk) {
    _preRollChunks.add(chunk);
    _preRollSamples += chunk.length ~/ 2;
    final limit = preRoll.inMicroseconds * sampleRate ~/ 1000000;
    while (_preRollSamples > limit && _preRollChunks.isNotEmpty) {
      _preRollSamples -= _preRollChunks.removeAt(0).length ~/ 2;
    }
  }

  void _dropPreRoll() {
    _preRollChunks.clear();
    _preRollSamples = 0;
  }

  double get _threshold {
    final adaptive = _noiseFloor * 3.2;
    return adaptive.clamp(speechThreshold, 0.08);
  }

  void _emitUtterance() {
    final speechSamples = _speechSamples;
    final pcm = _utterance.takeBytes();
    _resetSegmentation();
    if (speechSamples < minSpeech.inMicroseconds * sampleRate ~/ 1000000) {
      return;
    }
    if (pcm.isEmpty) return;
    _queue = _queue.then((_) => _handleUtterance(pcm));
  }

  Future<void> _handleUtterance(Uint8List pcm) async {
    if (_disposed) return;
    final String heard;
    try {
      heard = (await recognize(pcm)).trim();
    } catch (e) {
      _error = 'recognizer: $e';
      _notify();
      return;
    }
    if (heard.isEmpty) return;
    if (_disposed) return;

    final sourceLanguage = _sourceLanguage;
    final targetLanguage = _targetLanguage;
    final turn = InterpreterTurn(
      id: 'turn-${_turnSeq++}',
      source: heard,
      sourceLanguage: sourceLanguage,
      targetLanguage: targetLanguage,
    );
    _turns.add(turn);
    if (_turns.length > 200) _turns.removeAt(0);
    _phase = InterpreterPhase.translating;
    _notify();

    try {
      await for (final delta in translate(heard, targetLanguage)) {
        if (_disposed) return;
        if (delta.isEmpty) continue;
        turn.target += delta;
        _notify();
      }
    } catch (e) {
      turn.error = '$e';
      _error = 'translation: $e';
      _phase = InterpreterPhase.listening;
      _notify();
      return;
    }
    if (_disposed) return;
    if (turn.target.trim().isEmpty) {
      turn.error = 'empty translation';
      _phase = InterpreterPhase.listening;
      _notify();
      return;
    }

    if (_autoSwap) {
      final previous = _sourceLanguage;
      _sourceLanguage = _targetLanguage;
      _targetLanguage = previous;
    }

    if (_speakReplies && !_finishing) {
      _phase = InterpreterPhase.speaking;
      _notify();
      try {
        await speak(turn.target.trim());
      } catch (e) {
        _error = 'voice: $e';
      }
      _echoSamplesLeft = echoTail.inMicroseconds * sampleRate ~/ 1000000;
    }
    if (_disposed) return;
    _phase = _finishing ? InterpreterPhase.idle : InterpreterPhase.listening;
    _notify();
  }

  double _rms(Uint8List pcm16) {
    final data = ByteData.sublistView(pcm16);
    final count = pcm16.length ~/ 2;
    if (count == 0) return 0;
    var sum = 0.0;
    for (var i = 0; i < count; i++) {
      final sample = data.getInt16(i * 2, Endian.little) / 32768.0;
      sum += sample * sample;
    }
    return math.sqrt(sum / count);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_pcm?.cancel());
    _pcm = null;
    unawaited(closeMicrophone());
    super.dispose();
  }
}
