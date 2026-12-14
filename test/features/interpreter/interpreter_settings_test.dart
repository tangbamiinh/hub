import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/features/interpreter/services/interpreter_audio_route.dart';
import 'package:Kelivo/features/interpreter/services/interpreter_settings.dart';

/// The interpreter's settings are a single JSON blob in prefs. It has to
/// survive a half-written value and devices that drift between sessions.
void main() {
  group('InterpreterSettings', () {
    test('defaults keep the microphone honest', () {
      final settings = InterpreterSettings();
      expect(settings.speakReplies, isTrue);
      expect(settings.alternate, isFalse);
      expect(settings.carryContext, isTrue);
      expect(settings.showSource, isTrue);
      expect(settings.languages, ['en', 'vi', 'zh']);
      expect(settings.inputDeviceId, isNull);
      expect(settings.outputDeviceId, isNull);
    });

    test('round-trips through JSON', () {
      final settings = InterpreterSettings(
        speakReplies: false,
        alternate: true,
        carryContext: false,
        showSource: false,
        languages: const ['vi'],
        inputDeviceId: 12,
        inputDeviceLabel: 'Bluetooth headset · AirPods',
        outputDeviceId: 13,
        outputDeviceLabel: 'Bluetooth headset · AirPods',
      );
      final restored = InterpreterSettings.fromJson(settings.toJson());
      expect(restored.speakReplies, isFalse);
      expect(restored.alternate, isTrue);
      expect(restored.carryContext, isFalse);
      expect(restored.showSource, isFalse);
      expect(restored.languages, ['vi']);
      expect(restored.inputDeviceId, 12);
      expect(restored.outputDeviceLabel, 'Bluetooth headset · AirPods');
    });

    test('a missing or empty language list falls back to all three', () {
      final restored = InterpreterSettings.fromJson(const {});
      expect(restored.languages, ['en', 'vi', 'zh']);
      final emptied = InterpreterSettings.fromJson(const {
        'languages': <String>[],
      });
      expect(emptied.languages, ['en', 'vi', 'zh']);
    });

    test('unknown language codes are dropped', () {
      final restored = InterpreterSettings.fromJson(const {
        'languages': ['ja', 'zh', 'vi'],
      });
      expect(restored.languages, ['vi', 'zh']);
    });

    test('copy does not share the language list', () {
      final settings = InterpreterSettings();
      final copy = settings.copy()..languages.add('en');
      expect(settings.languages.length, 3);
      expect(copy.languages.length, 4);
    });
  });

  group('InterpreterAudioSnapshot', () {
    const mic = InterpreterAudioDevice(
      id: 1,
      label: 'Phone microphone',
      type: 'Phone microphone',
      isInput: true,
      isOutput: false,
    );
    const speaker = InterpreterAudioDevice(
      id: 2,
      label: 'Speaker',
      type: 'Speaker',
      isInput: false,
      isOutput: true,
    );
    const headset = InterpreterAudioDevice(
      id: 3,
      label: 'Bluetooth headset · AirPods',
      type: 'Bluetooth headset',
      isInput: false,
      isOutput: true,
    );

    test('a headset is recognised as a headset', () {
      expect(headset.isHeadset, isTrue);
      expect(speaker.isHeadset, isFalse);
      expect(mic.isHeadset, isFalse);
    });

    test('falls back to a connected headset when nothing is chosen', () {
      const snapshot = InterpreterAudioSnapshot(
        inputs: [mic],
        outputs: [speaker, headset],
        selectable: true,
      );
      expect(snapshot.output(null)?.id, 3);
      expect(snapshot.output(2)?.id, 2);
      expect(snapshot.find(9), isNull);
    });

    test('no headset means the speaker stays the output', () {
      const snapshot = InterpreterAudioSnapshot(
        inputs: [mic],
        outputs: [speaker],
        selectable: true,
      );
      expect(snapshot.output(null), isNull);
    });
  });
}
