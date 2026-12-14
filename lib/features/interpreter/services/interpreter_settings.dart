import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'interpreter_languages.dart';

/// Everything the realtime interpreter remembers between sessions.
///
/// These used to be toggles pinned to the bottom of the live screen, where they
/// competed for space with the microphone and were impossible to reach mid
/// conversation. They live on their own settings screen now, and they persist.
class InterpreterSettings {
  InterpreterSettings({
    this.speakReplies = true,
    this.alternate = false,
    this.contextTurns = defaultContextTurns,
    this.showSource = true,
    this.modelThinking = false,
    this.languages = const ['en', 'vi', 'zh'],
    this.inputDeviceId,
    this.inputDeviceLabel,
    this.outputDeviceId,
    this.outputDeviceLabel,
  });

  static const String storageKey = 'interpreter_settings_v1';

  /// Read the replies out loud. Off is a text-only session.
  bool speakReplies;

  /// Rotate source and target when the other side speaks.
  bool alternate;

  /// The sizes the interpreter offers for the context window, in turns.
  ///
  /// Three is the conversational default: enough for a name introduced a
  /// moment ago, small enough that the prompt stays around 200 tokens.
  static const List<int> contextChoices = [0, 3, 6];

  static const int defaultContextTurns = 3;

  /// Roughly how much of a turn one context entry costs, labels included.
  static const int contextCharactersPerTurn = 260;

  /// How many earlier turns ride along in the translation prompt (0 = none).
  int contextTurns;

  /// The character budget that goes with [contextTurns].
  int get contextCharacters => contextTurns * contextCharactersPerTurn;

  /// Show the recognised sentence above each translation.
  bool showSource;

  /// Let the model reason before it answers.
  ///
  /// Off by default: a translation is a rewrite, and a reasoning pass costs
  /// whole seconds per sentence in a conversation that has to keep up.
  bool modelThinking;

  /// The languages the recogniser is allowed to hear.
  List<String> languages;

  int? inputDeviceId;
  String? inputDeviceLabel;
  int? outputDeviceId;
  String? outputDeviceLabel;

  InterpreterSettings copy() => InterpreterSettings(
    speakReplies: speakReplies,
    alternate: alternate,
    contextTurns: contextTurns,
    showSource: showSource,
    modelThinking: modelThinking,
    languages: List<String>.of(languages),
    inputDeviceId: inputDeviceId,
    inputDeviceLabel: inputDeviceLabel,
    outputDeviceId: outputDeviceId,
    outputDeviceLabel: outputDeviceLabel,
  );

  Map<String, Object?> toJson() => {
    'speakReplies': speakReplies,
    'alternate': alternate,
    'contextTurns': contextTurns,
    'showSource': showSource,
    'modelThinking': modelThinking,
    'languages': languages,
    'inputDeviceId': inputDeviceId,
    'inputDeviceLabel': inputDeviceLabel,
    'outputDeviceId': outputDeviceId,
    'outputDeviceLabel': outputDeviceLabel,
  };

  factory InterpreterSettings.fromJson(Map<String, Object?> json) {
    List<String> codes(Object? value) {
      if (value is List) {
        return InterpreterLanguagePool.sanitize(value.map((e) => '$e'));
      }
      return List<String>.of(InterpreterLanguagePool.defaults);
    }

    int? deviceId(Object? value) => value is num ? value.toInt() : null;
    String? deviceLabel(Object? value) =>
        value is String && value.trim().isNotEmpty ? value : null;

    return InterpreterSettings(
      speakReplies: json['speakReplies'] != false,
      alternate: json['alternate'] == true,
      // Sessions saved before the size was selectable carry a boolean.
      contextTurns: switch (json['contextTurns']) {
        final num turns => turns.toInt(),
        _ => json['carryContext'] == false ? 0 : defaultContextTurns,
      },
      showSource: json['showSource'] != false,
      modelThinking: json['modelThinking'] == true,
      languages: codes(json['languages']),
      inputDeviceId: deviceId(json['inputDeviceId']),
      inputDeviceLabel: deviceLabel(json['inputDeviceLabel']),
      outputDeviceId: deviceId(json['outputDeviceId']),
      outputDeviceLabel: deviceLabel(json['outputDeviceLabel']),
    );
  }

  static Future<InterpreterSettings> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return InterpreterSettings();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return InterpreterSettings();
      return InterpreterSettings.fromJson(
        decoded.map((key, value) => MapEntry('$key', value)),
      );
    } catch (_) {
      // A corrupt or half-migrated value must not stop the interpreter.
      return InterpreterSettings();
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, jsonEncode(toJson()));
  }
}
