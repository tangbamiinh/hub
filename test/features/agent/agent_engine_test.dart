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
      speak: (_) async {},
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
    await _waitFor(() => engine.phase == AgentPhase.listening);
  });

  test('hands the earlier turns to the next reply', () async {
    final feed = _Feed();
    final historyLengths = <int>[];
    var opens = 0;
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async {
        opens++;
        return feed.stream;
      },
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      respond: (history, _) async* {
        historyLengths.add(history.length);
        yield history.isEmpty ? 'first reply' : 'second reply';
      },
      speak: (_) async {},
      echoTail: Duration.zero,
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
    await _waitFor(() => opens >= 2);
    await _sleepForRearm(feed);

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
      speak: (_) async {},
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
      speak: (_) async {},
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
      speak: (_) async {},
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

  test('speaks Chinese sentences from one delta and rearms the mic', () async {
    final feed = _Feed();
    final spoken = <String>[];
    var opens = 0;
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async {
        opens++;
        return feed.stream;
      },
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      respond: (_, __) async* {
        yield '请预订一张四人桌。我要靠窗的位置。';
      },
      speak: (text) async => spoken.add(text),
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
    await _waitFor(() => engine.phase == AgentPhase.listening);
    await _waitFor(() => opens >= 2);

    expect(spoken, ['请预订一张四人桌。', '我要靠窗的位置。']);
  });

  test('mutes the microphone while speaking and listens after', () async {
    final feed = _Feed();
    final gate = Completer<void>();
    var recognized = 0;
    var opens = 0;
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async {
        opens++;
        return feed.stream;
      },
      closeMicrophone: () async {},
      recognize: (_) async {
        recognized++;
        return 'hello there';
      },
      respond: (_, __) async* {
        yield 'This is a long enough sentence.';
      },
      speak: (_) async => gate.future,
      echoTail: Duration.zero,
    );
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.phase == AgentPhase.speaking);

    // Speech while the reply plays is dropped, not recognized.
    feed.speak();
    feed.pause(50);
    await _settle();
    expect(recognized, 1);

    gate.complete();
    await _waitFor(() => engine.phase == AgentPhase.listening);
    await _waitFor(() => opens >= 2);
    await _sleepForRearm(feed);
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.length == 2);
    expect(recognized, 2);
  });

  test('echo tail swallows audio right after playback', () async {
    final feed = _Feed();
    var recognized = 0;
    var opens = 0;
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async {
        opens++;
        return feed.stream;
      },
      closeMicrophone: () async {},
      recognize: (_) async {
        recognized++;
        return 'hello there';
      },
      respond: (_, __) async* {
        yield 'This is a long enough sentence.';
      },
      speak: (_) async {},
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
    await _waitFor(() => opens >= 2);
    await _sleepForRearm(feed);

    // 10 chunks = 200 ms, inside the 450 ms echo tail: ignored.
    feed.speak(10);
    feed.pause(5);
    await _settle();
    expect(recognized, 1);

    // Let the rest of the tail run out (25 chunks = 500 ms), then talk.
    feed.pause(25);
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.length == 2);
    expect(recognized, 2);
  });

  test('clear drops the earlier turns from the next reply', () async {
    final feed = _Feed();
    final historyLengths = <int>[];
    var opens = 0;
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async {
        opens++;
        return feed.stream;
      },
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      respond: (history, _) async* {
        historyLengths.add(history.length);
        yield history.isEmpty ? 'first reply' : 'second reply';
      },
      speak: (_) async {},
      echoTail: Duration.zero,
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
    await _waitFor(() => opens >= 2);
    await _sleepForRearm(feed);

    engine.clear();
    expect(engine.turns, isEmpty);

    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.length == 1);
    await _waitFor(() => engine.turns.single.reply.isNotEmpty);

    expect(historyLengths, [0, 0]);
  });

  test('interrupt drops pending sentences and returns to listening', () async {
    final feed = _Feed();
    final spoken = <String>[];
    final gate = Completer<void>();
    var opens = 0;
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async {
        opens++;
        return feed.stream;
      },
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      respond: (_, __) async* {
        yield 'This is the first sentence. ';
        yield 'This is the second sentence.';
      },
      speak: (text) async {
        spoken.add(text);
        await gate.future;
        throw StateError('TTS playback stopped.');
      },
      echoTail: Duration.zero,
    );
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.phase == AgentPhase.speaking);
    expect(spoken, ['This is the first sentence.']);

    engine.interrupt();
    gate.complete();
    await _waitFor(() => engine.phase == AgentPhase.listening);
    await _waitFor(() => opens >= 2);

    expect(spoken, ['This is the first sentence.']);
    expect(engine.error, isNull);

    await _sleepForRearm(feed);
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.length == 2);
  });

  test('speakReplies off keeps the reply text and skips TTS', () async {
    final feed = _Feed();
    final spoken = <String>[];
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      respond: (_, __) async* {
        yield 'This is the first sentence. ';
        yield 'This is the second sentence.';
      },
      speak: (text) async {
        spoken.add(text);
      },
      echoTail: Duration.zero,
    )..speakReplies = false;
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.isNotEmpty);
    await _waitFor(
      () =>
          engine.turns.single.reply ==
          'This is the first sentence. This is the second sentence.',
    );
    await _waitFor(() => engine.phase == AgentPhase.listening);

    expect(spoken, isEmpty);
    expect(engine.turns.single.failed, isFalse);
  });

  test('restoreTurns replaces the visible history and clears errors', () {
    final engine = AgentEngine(
      sampleRate: _rate,
      openMicrophone: () async => const Stream<Uint8List>.empty(),
      closeMicrophone: () async {},
      recognize: (_) async => '',
      respond: (_, __) async* {},
      speak: (_) async {},
    );
    addTearDown(engine.dispose);

    final first = AgentTurn(id: 'u1', user: 'hello')..reply = 'hi';
    engine.restoreTurns([first]);
    expect(engine.turns, hasLength(1));
    expect(engine.turns.single.reply, 'hi');
    expect(engine.error, isNull);

    final second = AgentTurn(id: 'u2', user: 'again')..reply = 'sure';
    engine.restoreTurns([second]);
    expect(engine.turns, hasLength(1));
    expect(engine.turns.single.id, 'u2');
  });
}

/// The microphone reopen is fire-and-forget after a reply. Give it a moment so
/// the feed delivers to the new listener and the echo tail is restored.
Future<void> _sleepForRearm(_Feed feed) async {
  await Future<void>.delayed(const Duration(milliseconds: 10));
  feed.pause(1);
  await Future<void>.delayed(const Duration(milliseconds: 5));
}
