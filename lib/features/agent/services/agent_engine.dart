import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'agent_turn.dart';

export 'agent_turn.dart';

/// A microphone boundary the engine can drive without knowing which recorder is
/// behind it.
typedef AgentPcmSource = Future<Stream<Uint8List>> Function();

enum AgentPhase { idle, listening, thinking, failed }

/// Continuous voice agent: capture, cut on silence, recognize, reply.
///
/// The capture and segmentation state machine is forked from
/// `InterpreterEngine` on purpose: the interpreter lane stays untouched and
/// shippable while this lane grows its own loop. M1 is text only -- the reply
/// streams into the turn list and no voice is spoken.
class AgentEngine extends ChangeNotifier {
  AgentEngine({
    required this.openMicrophone,
    required this.closeMicrophone,
    required this.recognize,
    required this.respond,
    this.sampleRate = 16000,
    this.speechThreshold = 0.012,
    this.silenceHold = const Duration(milliseconds: 480),
    this.softPause = const Duration(milliseconds: 220),
    this.segmentTarget = const Duration(milliseconds: 4500),
    this.minSpeech = const Duration(milliseconds: 280),
    this.preRoll = const Duration(milliseconds: 320),
    this.maxUtterance = const Duration(seconds: 15),
  });

  final AgentPcmSource openMicrophone;
  final Future<void> Function() closeMicrophone;
  final Future<String> Function(Uint8List pcm16) recognize;

  /// Streams the assistant reply for [text]. [history] holds the turns before
  /// the current one, oldest first.
  final Stream<String> Function(List<AgentTurn> history, String text) respond;

  final int sampleRate;
  final double speechThreshold;

  /// A pause this long always ends a segment.
  final Duration silenceHold;

  /// A shorter pause that ends a segment once enough speech has piled up.
  final Duration softPause;

  /// How much speech makes a [softPause] good enough to cut on.
  final Duration segmentTarget;

  final Duration minSpeech;
  final Duration preRoll;

  /// Longest single utterance the VAD may collect. Longer than the
  /// interpreter's 7 s because a spoken request is not a translation sentence.
  final Duration maxUtterance;

  final List<AgentTurn> _turns = <AgentTurn>[];
  List<AgentTurn> get turns => List.unmodifiable(_turns);

  AgentPhase _phase = AgentPhase.idle;
  AgentPhase get phase => _phase;

  double _level = 0;

  /// Smoothed input level, 0..1, for the microphone meter.
  double get level => _level;

  String? _error;
  String? get error => _error;

  double _noiseFloor = 0.003;
  double get noiseFloor => _noiseFloor;

  /// Recent speech level, so a pause can be recognised in a noisy room.
  double _speechLevel = 0;

  StreamSubscription<Uint8List>? _pcm;
  final List<Uint8List> _preRollChunks = <Uint8List>[];
  final BytesBuilder _utterance = BytesBuilder(copy: true);
  bool _inSpeech = false;
  int _speechSamples = 0;
  int _silenceSamples = 0;
  int _speechRunSamples = 0;
  bool _finishing = false;
  bool _disposed = false;
  int _turnSeq = 0;
  Future<void> _queue = Future<void>.value();

  bool get isRunning =>
      _phase == AgentPhase.listening || _phase == AgentPhase.thinking;

  Future<void> start() async {
    if (isRunning || _disposed) return;
    _error = null;
    _resetSegmentation();
    try {
      final stream = await openMicrophone();
      if (_disposed) return;
      _pcm = stream.listen(
        _onPcm,
        onError: (Object e) {
          _error = 'microphone: $e';
          _phase = AgentPhase.failed;
          _notify();
        },
        cancelOnError: false,
      );
      _phase = AgentPhase.listening;
      _notify();
    } catch (e) {
      _error = '$e';
      _phase = AgentPhase.failed;
      _notify();
    }
  }

  Future<void> stop() async {
    if (!isRunning) return;
    _finishing = true;
    // Flush the tail of an utterance the speaker was still finishing.
    if (_inSpeech) _emitUtterance();
    await _pcm?.cancel();
    _pcm = null;
    try {
      await closeMicrophone();
    } catch (_) {
      // A recorder that refuses to stop must not keep the screen stuck.
    }
    // A reply in flight may be waiting on the network; stop must not wait.
    await _queue.timeout(const Duration(seconds: 2), onTimeout: () {});
    _finishing = false;
    _phase = AgentPhase.idle;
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
    _level = 0;
  }

  void _onPcm(Uint8List chunk) {
    if (_disposed || chunk.length < 2) return;
    final rms = _rms(chunk);
    _level = _level * 0.6 + math.min(1, rms * 12) * 0.4;
    if (rms >= _threshold * 2) {
      _speechLevel = _speechLevel == 0 ? rms : _speechLevel * 0.92 + rms * 0.08;
    } else {
      // Let an old peak fade: a room that went quiet must stop gating on it.
      _speechLevel *= 0.995;
    }
    final speaking = rms >= _gate;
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
        // A monologue with no breaths at all still has to reach the model:
        // the ceiling is enforced while talking, not only on a pause.
        if (_shouldCut()) _emitUtterance();
      }
    } else {
      _speechRunSamples = 0;
      // Track the room, not the sentence: the floor only learns from silence.
      _noiseFloor = (_noiseFloor * 0.98) + (math.min(rms, 0.05) * 0.02);
      if (_inSpeech) {
        _silenceSamples += samples;
        _utterance.add(chunk);
        if (_shouldCut()) _emitUtterance();
      } else {
        _pushPreRoll(chunk);
      }
    }
    _notify();
  }

  /// Three tiers, cheapest first: a real pause, then a breath once the segment
  /// is already sentence-length, then the hard ceiling.
  bool _shouldCut() {
    final perMs = sampleRate ~/ 1000;
    if (perMs <= 0) return true;
    final silenceMs = _silenceSamples ~/ perMs;
    final speechMs = _speechSamples ~/ perMs;
    if (silenceMs >= silenceHold.inMilliseconds) return true;
    if (silenceMs >= softPause.inMilliseconds &&
        speechMs >= segmentTarget.inMilliseconds) {
      return true;
    }
    return speechMs + silenceMs >= maxUtterance.inMilliseconds;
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

  double get _threshold {
    final adaptive = _noiseFloor * 3.2;
    return adaptive.clamp(speechThreshold, 0.08);
  }

  /// Speech has to clear the room floor and stay within reach of the level in
  /// this sentence; a pause is a drop relative to the speaker.
  double get _gate => math.max(_threshold, _speechLevel * 0.3);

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
    _error = null;

    final history = List<AgentTurn>.unmodifiable(_turns);
    final turn = AgentTurn(id: 'agent-turn-${_turnSeq++}', user: heard);
    _turns.add(turn);
    if (_turns.length > 200) _turns.removeAt(0);
    _phase = AgentPhase.thinking;
    _notify();

    try {
      await for (final delta in respond(history, heard)) {
        if (_disposed) return;
        if (delta.isEmpty) continue;
        turn.reply += delta;
        _notifyStreaming();
      }
    } catch (e) {
      turn.error = '$e';
      _error = 'reply: $e';
      _phase = _finishing ? AgentPhase.idle : AgentPhase.listening;
      _notify();
      return;
    }
    if (_disposed) return;
    if (turn.reply.trim().isEmpty) {
      turn.error = 'empty reply';
      _phase = _finishing ? AgentPhase.idle : AgentPhase.listening;
      _notify();
      return;
    }
    _phase = _finishing ? AgentPhase.idle : AgentPhase.listening;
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

  Timer? _streamNotify;

  /// Streaming deltas arrive far faster than a phone screen can redraw: one
  /// notification per token rebuilt the whole page dozens of times a second.
  /// The final state is always delivered by [_notify].
  void _notifyStreaming() {
    if (_disposed || _streamNotify != null) return;
    _streamNotify = Timer(const Duration(milliseconds: 50), () {
      _streamNotify = null;
      _notify();
    });
  }

  void _notify() {
    _streamNotify?.cancel();
    _streamNotify = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _streamNotify?.cancel();
    _streamNotify = null;
    unawaited(_pcm?.cancel());
    _pcm = null;
    unawaited(closeMicrophone());
    super.dispose();
  }
}
