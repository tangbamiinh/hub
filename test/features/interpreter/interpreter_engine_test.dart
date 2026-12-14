import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/core/services/asr/asr_service_options.dart';
import 'package:Kelivo/features/interpreter/services/interpreter_asr.dart';
import 'package:Kelivo/features/interpreter/services/interpreter_engine.dart';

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
  // Broadcast: the engine reopens capture after every spoken reply, and a
  // single-subscription stream would refuse the second listen.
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

  /// A room that is never quiet: an air conditioner sits above any absolute
  /// gate, but far below the person talking.
  void room([int chunks = 5]) {
    for (var i = 0; i < chunks; i++) {
      _controller.add(_tone(0.02));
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
  test('cuts one utterance on silence and translates it', () async {
    final feed = _Feed();
    final heard = <String>[];
    final spoken = <String>[];
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (pcm16) async {
        heard.add('${pcm16.length}');
        return 'hello there';
      },
      translate: (turn, _) async* {
        yield 'xin chào';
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
    await _waitFor(() => engine.turns.single.target.isNotEmpty);

    expect(engine.turns, hasLength(1));
    expect(engine.turns.single.source, 'hello there');
    expect(engine.turns.single.target, 'xin chào');
    expect(heard, hasLength(1));
    expect(spoken, ['xin chào']);
  });

  test('drops a blip shorter than the minimum speech', () async {
    final feed = _Feed();
    var recognized = 0;
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async {
        recognized++;
        return 'noise';
      },
      translate: (_, __) async* {
        yield 'noise';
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

  test('ignores the microphone while its own voice plays', () async {
    final feed = _Feed();
    final spoken = <String>[];
    final playback = Completer<void>();
    var recognized = 0;
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async {
        recognized++;
        return 'turn $recognized';
      },
      translate: (turn, _) async* {
        yield 'translated ${turn.source}';
      },
      speak: (text) async {
        spoken.add(text);
        await playback.future;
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
    await _waitFor(() => engine.phase == InterpreterPhase.speaking);

    // What the microphone hears now is the phone's own speaker.
    feed.speak(40);
    feed.pause(40);
    await _settle();
    expect(recognized, 1);

    playback.complete();
    await _waitFor(() => engine.phase == InterpreterPhase.listening);

    // The echo tail swallows the first ~0.5 s after the speaker stops, so feed
    // a longer utterance than the tail before expecting a new turn.
    feed.speak(200);
    feed.pause(50);
    await _waitFor(() => engine.turns.length == 2);
    expect(engine.turns.last.target, 'translated turn 2');
    expect(spoken, hasLength(2));
  });

  test('swaps the pair after a turn when alternating', () async {
    final feed = _Feed();
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'hi',
      translate: (_, __) async* {
        yield 'chào';
      },
      speak: (_) async {},
    );
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });
    engine
      ..sourceLanguage = 'en'
      ..targetLanguage = 'vi'
      ..autoSwap = true;
    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.isNotEmpty);
    await _waitFor(() => engine.phase == InterpreterPhase.listening);

    expect(engine.sourceLanguage, 'vi');
    expect(engine.targetLanguage, 'en');
  });

  test('cuts continuous speech at a breath, not at the ceiling', () async {
    final feed = _Feed();
    final sizes = <int>[];
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (pcm16) async {
        sizes.add(pcm16.length);
        return 'part ${sizes.length}';
      },
      translate: (_, __) async* {
        yield 'ok';
      },
      speak: (_) async {},
    )..speakReplies = false;
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    // Talking without ever stopping: 4.8 s of speech and a 240 ms breath,
    // which is under `silenceHold` and used to run to the 12 s ceiling.
    for (var i = 0; i < 4; i++) {
      feed.speak(240);
      feed.pause(12);
    }
    await _waitFor(() => engine.turns.length >= 2);
    await feed.close();

    final seconds = sizes.first / (2 * _rate);
    expect(seconds, greaterThan(4));
    expect(seconds, lessThan(6));
  });

  test('cuts at a pause in a room that is never quiet', () async {
    final feed = _Feed();
    final sizes = <int>[];
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (pcm16) async {
        sizes.add(pcm16.length);
        return 'part ${sizes.length}';
      },
      translate: (_, __) async* {
        yield 'ok';
      },
      speak: (_) async {},
    )..speakReplies = false;
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.room(40); // the fan, above the 0.012 absolute gate
    for (var i = 0; i < 4 && sizes.isEmpty; i++) {
      feed.speak(240);
      feed.room(12);
    }
    await _waitFor(() => sizes.isNotEmpty);
    await feed.close();

    final seconds = sizes.first / (2 * _rate);
    expect(seconds, lessThan(6), reason: 'a pause in the fan must still cut');
  });

  test('cuts a monologue at the ceiling even without a pause', () async {
    final feed = _Feed();
    final sizes = <int>[];
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (pcm16) async {
        sizes.add(pcm16.length);
        return 'part ${sizes.length}';
      },
      translate: (_, __) async* {
        yield 'ok';
      },
      speak: (_) async {},
    )..speakReplies = false;
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak(500); // 10 s of speech, not one pause
    await _waitFor(() => sizes.isNotEmpty);
    await feed.close();

    final seconds = sizes.first / (2 * _rate);
    expect(seconds, lessThan(8));
    expect(seconds, greaterThan(6));
  });

  test('never moves the pair when the source is on auto', () async {
    final feed = _Feed();
    final heard = <String>[];
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'Cho tôi một bàn bốn người',
      translate: (turn, _) async* {
        heard.add(turn.targetLanguage);
        yield 'ok';
      },
      speak: (_) async {},
    )..speakReplies = false;
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });
    engine
      ..sourceLanguage = 'auto'
      ..targetLanguage = 'en';

    await engine.start();
    feed.pause();
    feed.speak(120);
    feed.pause(30);
    await _waitFor(() => engine.turns.length == 1);
    feed.speak(120);
    feed.pause(30);
    await _waitFor(() => engine.turns.length == 2);
    await feed.close();

    expect(engine.sourceLanguage, 'auto', reason: 'the chip must stay on auto');
    expect(engine.targetLanguage, 'en', reason: 'the answer language is fixed');
    expect(engine.turns.first.sourceLanguage, 'vi', reason: 'labelled by ear');
    expect(heard, ['en', 'en']);
  });

  test('swaps only when the other side speaks', () async {
    final feed = _Feed();
    final replies = ['Cho tôi một bàn', 'A table for four, please'];
    var call = 0;
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => replies[call++ % replies.length],
      translate: (_, __) async* {
        yield 'ok';
      },
      speak: (_) async {},
    )..speakReplies = false;
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });
    engine
      ..sourceLanguage = 'vi'
      ..targetLanguage = 'en';

    await engine.start();
    feed.pause();
    feed.speak(120);
    feed.pause(30);
    await _waitFor(() => engine.turns.length == 1);
    // Vietnamese in, Vietnamese out: nobody else spoke, so nothing rotates.
    expect(engine.sourceLanguage, 'vi');
    expect(engine.targetLanguage, 'en');

    feed.speak(120);
    feed.pause(30);
    await _waitFor(() => engine.turns.length == 2);
    await feed.close();

    // English heard while the target is English: the pair rotates for the reply.
    expect(engine.sourceLanguage, 'en');
    expect(engine.targetLanguage, 'vi');
  });

  test('hands the earlier turns to the translator as context', () async {
    final feed = _Feed();
    final seen = <List<InterpreterTurn>>[];
    var count = 0;
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'line ${++count}',
      translate: (turn, recent) async* {
        seen.add(List.of(recent));
        yield '${turn.source} ok';
      },
      speak: (_) async {},
    )..speakReplies = false;
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    feed.pause();
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.phase == InterpreterPhase.listening);
    feed.speak();
    feed.pause(50);
    await _waitFor(() => engine.turns.length == 2);
    await _waitFor(() => engine.phase == InterpreterPhase.listening);

    expect(seen, hasLength(2));
    expect(seen.first, isEmpty, reason: 'the first turn has nothing before it');
    expect(seen.last.single.source, 'line 1');
    expect(seen.last.single.target, 'line 1 ok');
  });

  test('caps the context and skips turns that failed', () async {
    final feed = _Feed();
    final seen = <List<String>>[];
    var count = 0;
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'line ${++count}',
      contextTurns: 2,
      translate: (turn, recent) async* {
        seen.add([for (final turn in recent) turn.source]);
        if (turn.source == 'line 2') throw StateError('model down');
        yield '${turn.source} ok';
      },
      speak: (_) async {},
    )..speakReplies = false;
    addTearDown(() async {
      await feed.close();
      engine.dispose();
    });

    await engine.start();
    for (var i = 0; i < 4; i++) {
      feed.pause();
      feed.speak();
      feed.pause(50);
      await _waitFor(() => engine.turns.length == i + 1);
      await _waitFor(() => engine.phase == InterpreterPhase.listening);
    }

    expect(seen.last, ['line 1', 'line 3']);
    expect(seen, everyElement(hasLength(lessThanOrEqualTo(2))));
  });

  test('reopens the capture stream when the recorder goes quiet', () async {
    final feeds = <_Feed>[];
    var opens = 0;
    var recognized = 0;
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async {
        opens++;
        final feed = _Feed();
        feeds.add(feed);
        return feed.stream;
      },
      closeMicrophone: () async {},
      recognize: (_) async => 'heard ${++recognized}',
      translate: (_, __) async* {
        yield 'ok';
      },
      speak: (_) async {},
      microphoneWatchdog: const Duration(milliseconds: 120),
      echoTail: Duration.zero,
    );
    addTearDown(() async {
      for (final feed in feeds) {
        await feed.close();
      }
      engine.dispose();
    });

    await engine.start();
    feeds.single.pause();
    feeds.single.speak();
    feeds.single.pause(50);
    await _waitFor(() => engine.turns.length == 1);
    await _waitFor(() => engine.phase == InterpreterPhase.listening);

    // The recorder stops delivering without closing: no chunks, no error.
    await _waitFor(() => opens >= 2);
    await _waitFor(() => feeds.length == 2);
    feeds.last.pause();
    feeds.last.speak();
    feeds.last.pause(50);
    await _waitFor(() => engine.turns.length == 2);
    expect(engine.turns.last.source, 'heard 2');
  });

  test('speaks each sentence as soon as the translator finishes it', () async {
    final feed = _Feed();
    final spoken = <String>[];
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'hello there',
      translate: (_, __) async* {
        yield 'Please reserve a table';
        yield ' for four tonight. ';
        yield 'Thank you very much.';
      },
      speak: (text) async => spoken.add(text),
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
    await _waitFor(() => spoken.length >= 2);

    // Two sentences out of three deltas: the voice does not wait for the end
    // of the reply, and the tail without a terminator is still spoken.
    expect(spoken, [
      'Please reserve a table for four tonight.',
      'Thank you very much.',
    ]);
  });

  test('tells the translator which language it heard', () async {
    final feed = _Feed();
    String? heardLanguage;
    final engine = InterpreterEngine(
      sampleRate: _rate,
      openMicrophone: () async => feed.stream,
      closeMicrophone: () async {},
      recognize: (_) async => 'cho tôi một bàn',
      translate: (turn, _) async* {
        heardLanguage = turn.sourceLanguage;
        yield 'a table for me';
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
    await _waitFor(() => heardLanguage != null);

    expect(heardLanguage, 'vi');
    expect(engine.turns.single.targetLanguage, 'en');
  });

  test('refuses the system recognizer for continuous translation', () {
    expect(
      () => InterpreterRecognizer.from(SystemAsrOptions()),
      throwsA(isA<InterpreterRecognizerUnsupported>()),
    );
  });
}
