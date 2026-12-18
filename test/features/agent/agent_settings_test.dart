import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Kelivo/features/agent/services/agent_settings.dart';

/// The agent settings are one JSON blob in prefs. They have to survive a
/// half-written value and out-of-range numbers from a hand-edited file.
void main() {
  group('AgentSettings', () {
    test('defaults match the spoken-lane targets', () {
      final settings = AgentSettings();
      expect(settings.speakReplies, isTrue);
      expect(settings.showTranscript, isTrue);
      expect(settings.replyLanguage, 'auto');
      expect(settings.maxReplyTokens, AgentSettings.defaultMaxReplyTokens);
      expect(settings.maxReplyTokens, 220);
      expect(
        settings.maxUtteranceSeconds,
        AgentSettings.defaultMaxUtteranceSeconds,
      );
      expect(settings.maxUtteranceSeconds, 15);
      expect(settings.languages, ['en', 'vi', 'zh']);
      expect(settings.systemPrompt, isNull);
      expect(settings.providerKey, isNull);
      expect(settings.modelId, isNull);
      expect(settings.conversationId, isNull);
      expect(settings.inputDeviceId, isNull);
      expect(settings.inputDeviceLabel, isNull);
      expect(settings.outputDeviceId, isNull);
      expect(settings.outputDeviceLabel, isNull);
    });

    test('round-trips through JSON', () {
      final settings = AgentSettings(
        speakReplies: false,
        showTranscript: false,
        replyLanguage: 'vi',
        maxReplyTokens: 400,
        maxUtteranceSeconds: 20,
        languages: const ['vi'],
        systemPrompt: 'Speak like a teacher.',
        providerKey: 'umans',
        modelId: 'umans-deepseek-v4.1-flash',
        conversationId: 'voice-conv-1',
        inputDeviceId: 11,
        inputDeviceLabel: 'Phone microphone',
        outputDeviceId: 22,
        outputDeviceLabel: 'Pixel Buds',
      );
      final restored = AgentSettings.fromJson(settings.toJson());
      expect(restored.speakReplies, isFalse);
      expect(restored.showTranscript, isFalse);
      expect(restored.replyLanguage, 'vi');
      expect(restored.maxReplyTokens, 400);
      expect(restored.maxUtteranceSeconds, 20);
      expect(restored.languages, ['vi']);
      expect(restored.systemPrompt, 'Speak like a teacher.');
      expect(restored.providerKey, 'umans');
      expect(restored.modelId, 'umans-deepseek-v4.1-flash');
      expect(restored.conversationId, 'voice-conv-1');
      expect(restored.inputDeviceId, 11);
      expect(restored.inputDeviceLabel, 'Phone microphone');
      expect(restored.outputDeviceId, 22);
      expect(restored.outputDeviceLabel, 'Pixel Buds');
    });

    test('clamps numbers and rejects unknown reply languages', () {
      final low = AgentSettings.fromJson(const {
        'maxReplyTokens': 5,
        'maxUtteranceSeconds': 1,
        'replyLanguage': 'fr',
      });
      expect(low.maxReplyTokens, 64);
      expect(low.maxUtteranceSeconds, 3);
      expect(low.replyLanguage, 'auto');

      final high = AgentSettings.fromJson(const {
        'maxReplyTokens': 9999,
        'maxUtteranceSeconds': 999,
      });
      expect(high.maxReplyTokens, 1200);
      expect(high.maxUtteranceSeconds, 60);
    });

    test('unknown language codes are dropped and empty falls back to all', () {
      final restored = AgentSettings.fromJson(const {
        'languages': ['ja', 'zh', 'vi'],
      });
      expect(restored.languages, ['vi', 'zh']);

      final emptied = AgentSettings.fromJson(const {'languages': <String>[]});
      expect(emptied.languages, ['en', 'vi', 'zh']);
    });

    test('blank text fields become null', () {
      final restored = AgentSettings.fromJson(const {
        'systemPrompt': '   ',
        'providerKey': '',
        'modelId': '  ',
        'conversationId': '',
        'inputDeviceLabel': '   ',
        'outputDeviceLabel': '',
      });
      expect(restored.systemPrompt, isNull);
      expect(restored.providerKey, isNull);
      expect(restored.modelId, isNull);
      expect(restored.conversationId, isNull);
      expect(restored.inputDeviceLabel, isNull);
      expect(restored.outputDeviceLabel, isNull);
    });

    test('copy does not share the language list', () {
      final settings = AgentSettings();
      final copy = settings.copy()..languages.add('en');
      expect(settings.languages.length, 3);
      expect(copy.languages.length, 4);
    });
  });

  group('persistence', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('saves and loads the whole screen', () async {
      final settings = AgentSettings(
        speakReplies: false,
        showTranscript: false,
        replyLanguage: 'zh',
        maxReplyTokens: 800,
        maxUtteranceSeconds: 30,
        languages: const ['en', 'zh'],
        systemPrompt: 'Keep answers short.',
        providerKey: 'umans',
        modelId: 'umans-deepseek-v4.1-flash',
        conversationId: 'voice-conv-1',
        inputDeviceId: 11,
        inputDeviceLabel: 'Phone microphone',
        outputDeviceId: 22,
        outputDeviceLabel: 'Pixel Buds',
      );
      await settings.save();

      final loaded = await AgentSettings.load();
      expect(loaded.speakReplies, isFalse);
      expect(loaded.showTranscript, isFalse);
      expect(loaded.replyLanguage, 'zh');
      expect(loaded.maxReplyTokens, 800);
      expect(loaded.maxUtteranceSeconds, 30);
      expect(loaded.languages, ['en', 'zh']);
      expect(loaded.systemPrompt, 'Keep answers short.');
      expect(loaded.providerKey, 'umans');
      expect(loaded.modelId, 'umans-deepseek-v4.1-flash');
      expect(loaded.conversationId, 'voice-conv-1');
      expect(loaded.inputDeviceId, 11);
      expect(loaded.inputDeviceLabel, 'Phone microphone');
      expect(loaded.outputDeviceId, 22);
      expect(loaded.outputDeviceLabel, 'Pixel Buds');
    });

    test('a corrupt value does not stop the agent', () async {
      SharedPreferences.setMockInitialValues({
        AgentSettings.storageKey: '{"speakReplies": fal',
      });
      final loaded = await AgentSettings.load();
      expect(loaded.speakReplies, isTrue);
      expect(loaded.languages, ['en', 'vi', 'zh']);
      expect(loaded.maxReplyTokens, 220);
    });
  });
}
