import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/features/agent/services/agent_engine.dart';

const _rate = 16000;
const _chunk = 320; // 20 ms of PCM16 mono at 16 kHz

Uint8List _tone(double amplitude) {
  final data = ByteData(_chunk * 2);
  for (var i = 0; i < _chunk; i++) {
    final sample = (math.sin(i / 3) * amplitude * 32767).round();
    data.setInt16(i * 2, sample, Endian.little);
  }
  return data.buffer.asUint8List();
}

Uint8List _silence() => Uint8List(_chunk * 2);

class _Feed {
  _Feed() : _controller = StreamController<Uint8List>.broadcast();

  final StreamController<Uint8List> _controller;

  Stream<Uint8List> get stream => _controller.stream;

  void speak([int chunks = 30, double amplitude = 0.35]) {
    for (var i = 0; i < chunks; i++) {
      _controller.add(_tone(amplitude));
    }
  }

  void pause([int chunks = 5]) {
    for (var i = 0; i < chunks; i++) {
      _controller.add(_silence());
    }
  }

  Future<void> close() => _controller.close();
}

Future<void> _settle([int rounds = 6]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('condition never became true');
}

void main() {
  test('cuts one utterance and streams the reply into the turn', () async {
    final feed = _Feed();
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      respond: (_, __) async* {
        yield 'Hi. ';
        await Future<void>.delayed(const Duration(milliseconds: 5));
        yield 'How can I help?';
      },
    );
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.isNotEmpty);
    await _waitFor(() => engine.turns.single.reply == 'Hi. How can I help?');

    expect(engine.turns, hasLength(1));
    expect(engine.turns.single.user, 'hello there');
    expect(engine.turns.single.failed, isFalse);
    expect(engine.phase, AgentPhase.listening);
  });

  test('hands the earlier turns to the next reply', () async {
    final feed = _Feed();
    final historyLengths = <int>[];
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      respond: (history, _) async* {
        historyLengths.add(history.length);
        yield history.isEmpty ? 'first reply' : 'second reply';
      },
    );
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.length == 1);
    await _waitFor(() => engine.phase == AgentPhase.listening);

    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.length == 2);
    await _waitFor(() => engine.turns.last.reply.isNotEmpty);

    expect(historyLengths, [0, 1]);
    expect(engine.turns.last.reply, 'second reply');
  });

  test('drops a blip shorter than the minimum speech', () async {
    final feed = _Feed();
    var recognized = 0;
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async {
        recognized++;
        return 'noise';
      },
      respond: (_, __) async* {
        yield 'unused';
      },
    );
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak(6); // 120 ms, under the 280 ms floor
    feed.pause(50);
    await _settle();

    expect(recognized, 0);
    expect(engine.turns, isEmpty);
  });

  test('a recognizer failure keeps the engine listening', () async {
    final feed = _Feed();
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => throw StateError('boom'),
      respond: (_, __) async* {
        yield 'unused';
      },
    );
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.error != null);

    expect(engine.error, contains('recognizer'));
    expect(engine.turns, isEmpty);
    expect(engine.phase, AgentPhase.listening);
  });

  test('a reply failure marks the turn and keeps listening', () async {
    final feed = _Feed();
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      respond: (_, __) async* {
        throw StateError('network down');
      },
    );
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.isNotEmpty);
    await _waitFor(() => engine.turns.single.failed);

    expect(engine.turns.single.error, contains('network down'));
    expect(engine.phase, AgentPhase.listening);
  });
}
