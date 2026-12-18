import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../interpreter/services/interpreter_languages.dart';

/// Everything the voice agent remembers between sessions.
///
/// The interpreter keeps its knobs in `interpreter_settings_v1`. The agent has
/// its own key so a change on one lane can never reset the other, and because
/// the two lanes need different defaults (a longer utterance ceiling, a shorter
/// spoken reply, and its own system prompt).
class AgentSettings {
  AgentSettings({
    this.speakReplies = true,
    this.showTranscript = true,
    this.replyLanguage = 'auto',
    this.maxReplyTokens = defaultMaxReplyTokens,
    this.maxUtteranceSeconds = defaultMaxUtteranceSeconds,
    this.languages = const ['en', 'vi', 'zh'],
    this.systemPrompt,
    this.providerKey,
    this.modelId,
    this.conversationId,
    this.inputDeviceId,
    this.inputDeviceLabel,
    this.outputDeviceId,
    this.outputDeviceLabel,
  });

  /// Local-only: registered in [BusinessKeyRegistry.localOnlyKeys], otherwise
  /// the boot migration treats it as business data and deletes it.
  static const String storageKey = 'agent_settings_v1';

  /// Spoken answers should be short. A voice turn of 220 tokens is about
  /// 20-30 seconds of speech at normal pace, which is already long.
  static const int defaultMaxReplyTokens = 220;

  /// 15 seconds is enough to dictate a request, unlike a translation sentence.
  static const int defaultMaxUtteranceSeconds = 15;

  static const List<String> replyLanguageChoices = ['auto', 'en', 'vi', 'zh'];

  /// Read the replies out loud. Off is a text-only session.
  bool speakReplies;

  /// Show the recognised sentence above each reply.
  bool showTranscript;

  /// `auto` answers in the language the user used. A fixed code forces it.
  String replyLanguage;

  /// Ceiling for the visible reply. Thinking tokens are off in v1.
  int maxReplyTokens;

  /// Longest single utterance the VAD may collect.
  int maxUtteranceSeconds;

  /// The languages the recogniser is allowed to hear.
  List<String> languages;

  /// Overrides the spoken-style default prompt when set.
  String? systemPrompt;

  /// Provider and model for the reply turn. Null means "use the app default".
  String? providerKey;
  String? modelId;

  /// The persisted chat conversation backing this voice session. Null means the
  /// next utterance starts a fresh conversation.
  String? conversationId;

  /// Chosen communication-route devices. Null means the system default.
  int? inputDeviceId;
  String? inputDeviceLabel;
  int? outputDeviceId;
  String? outputDeviceLabel;

  AgentSettings copy() => AgentSettings(
    speakReplies: speakReplies,
    showTranscript: showTranscript,
    replyLanguage: replyLanguage,
    maxReplyTokens: maxReplyTokens,
    maxUtteranceSeconds: maxUtteranceSeconds,
    languages: List<String>.of(languages),
    systemPrompt: systemPrompt,
    providerKey: providerKey,
    modelId: modelId,
    conversationId: conversationId,
    inputDeviceId: inputDeviceId,
    inputDeviceLabel: inputDeviceLabel,
    outputDeviceId: outputDeviceId,
    outputDeviceLabel: outputDeviceLabel,
  );

  Map<String, Object?> toJson() => {
    'speakReplies': speakReplies,
    'showTranscript': showTranscript,
    'replyLanguage': replyLanguage,
    'maxReplyTokens': maxReplyTokens,
    'maxUtteranceSeconds': maxUtteranceSeconds,
    'languages': languages,
    'systemPrompt': systemPrompt,
    'providerKey': providerKey,
    'modelId': modelId,
    'conversationId': conversationId,
    'inputDeviceId': inputDeviceId,
    'inputDeviceLabel': inputDeviceLabel,
    'outputDeviceId': outputDeviceId,
    'outputDeviceLabel': outputDeviceLabel,
  };

  factory AgentSettings.fromJson(Map<String, Object?> json) {
    List<String> codes(Object? value) {
      if (value is List) {
        return InterpreterLanguagePool.sanitize(value.map((e) => '$e'));
      }
      return List<String>.of(InterpreterLanguagePool.defaults);
    }

    String? text(Object? value) =>
        value is String && value.trim().isNotEmpty ? value.trim() : null;

    int? deviceId(Object? value) => value is num ? value.toInt() : null;

    int intInRange(Object? value, int fallback, int min, int max) {
      if (value is! num) return fallback;
      final clamped = value.toInt().clamp(min, max);
      return clamped;
    }

    final language = text(json['replyLanguage']) ?? 'auto';

    return AgentSettings(
      speakReplies: json['speakReplies'] != false,
      showTranscript: json['showTranscript'] != false,
      replyLanguage: replyLanguageChoices.contains(language)
          ? language
          : 'auto',
      maxReplyTokens: intInRange(
        json['maxReplyTokens'],
        defaultMaxReplyTokens,
        64,
        1200,
      ),
      maxUtteranceSeconds: intInRange(
        json['maxUtteranceSeconds'],
        defaultMaxUtteranceSeconds,
        3,
        60,
      ),
      languages: codes(json['languages']),
      systemPrompt: text(json['systemPrompt']),
      providerKey: text(json['providerKey']),
      modelId: text(json['modelId']),
      conversationId: text(json['conversationId']),
      inputDeviceId: deviceId(json['inputDeviceId']),
      inputDeviceLabel: text(json['inputDeviceLabel']),
      outputDeviceId: deviceId(json['outputDeviceId']),
      outputDeviceLabel: text(json['outputDeviceLabel']),
    );
  }

  static Future<AgentSettings> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return AgentSettings();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return AgentSettings();
      return AgentSettings.fromJson(
        decoded.map((key, value) => MapEntry('$key', value)),
      );
    } catch (_) {
      // A corrupt or half-migrated value must not stop the agent.
      return AgentSettings();
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, jsonEncode(toJson()));
  }
}
