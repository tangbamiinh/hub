import 'package:flutter/services.dart';

/// One input or output the phone reports.
class InterpreterAudioDevice {
  const InterpreterAudioDevice({
    required this.id,
    required this.label,
    required this.type,
    required this.isInput,
    required this.isOutput,
  });

  final int id;
  final String label;
  final String type;
  final bool isInput;
  final bool isOutput;

  /// Bluetooth and wired/USB endpoints are physically separated from the
  /// speaker, so the phone's own voice never reaches the microphone.
  bool get isHeadset =>
      type.startsWith('Bluetooth') ||
      type.startsWith('Wired') ||
      type.startsWith('USB') ||
      type.startsWith('Hearing aid');
}

class InterpreterAudioSnapshot {
  const InterpreterAudioSnapshot({
    required this.inputs,
    required this.outputs,
    required this.selectable,
  });

  const InterpreterAudioSnapshot.empty()
    : inputs = const <InterpreterAudioDevice>[],
      outputs = const <InterpreterAudioDevice>[],
      selectable = false;

  final List<InterpreterAudioDevice> inputs;
  final List<InterpreterAudioDevice> outputs;

  /// False on Android below 12, where only the speaker flag can be set.
  final bool selectable;

  InterpreterAudioDevice? find(int? id) {
    if (id == null) return null;
    for (final device in [...inputs, ...outputs]) {
      if (device.id == id) return device;
    }
    return null;
  }

  /// The device the session should actually run on.
  InterpreterAudioDevice? output(int? id) {
    final chosen = find(id);
    if (chosen != null) return chosen;
    for (final device in outputs) {
      if (device.isHeadset) return device;
    }
    return null;
  }
}

/// Talks to the Android route plugin (`hub/audio_route`).
///
/// Selection is applied to the *communication* route, which is why the
/// interpreter records with VOICE_COMMUNICATION and plays replies with
/// USAGE_VOICE_COMMUNICATION: both then follow the chosen device.
class InterpreterAudioRoute {
  static const MethodChannel _channel = MethodChannel('hub/audio_route');

  static Future<InterpreterAudioSnapshot> list() async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('list');
      if (raw == null) return const InterpreterAudioSnapshot.empty();
      List<InterpreterAudioDevice> parse(Object? value, {required bool input}) {
        final items = value is List ? value : const [];
        final seen = <String>{};
        return [
          for (final item in items)
            if (item is Map)
              // The phone reports the same microphone under two ids (built-in
              // and "audio device N"); one row per entry keeps the picker
              // honest without hiding a genuinely different endpoint.
              if (seen.add('${item['type']}|${item['label']}'))
                InterpreterAudioDevice(
                  id: (item['id'] as num?)?.toInt() ?? 0,
                  label: '${item['label'] ?? ''}',
                  type: '${item['type'] ?? ''}',
                  isInput: input,
                  isOutput: !input,
                ),
        ];
      }

      return InterpreterAudioSnapshot(
        inputs: parse(raw['inputs'], input: true),
        outputs: parse(raw['outputs'], input: false),
        selectable: raw['selectable'] == true,
      );
    } catch (_) {
      // Not Android, or the plugin is not built in: the session simply runs on
      // the system default route.
      return const InterpreterAudioSnapshot.empty();
    }
  }

  static Future<bool> select({int? inputId, int? outputId}) async {
    try {
      final applied = await _channel.invokeMethod<bool>('select', {
        'inputId': inputId,
        'outputId': outputId,
      });
      return applied ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> clear() async {
    try {
      await _channel.invokeMethod<void>('clear');
    } catch (_) {
      // Nothing to restore.
    }
  }
}
