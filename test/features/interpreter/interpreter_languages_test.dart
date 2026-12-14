import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/core/services/asr/asr_service_options.dart';
import 'package:Kelivo/features/interpreter/services/interpreter_languages.dart';

/// The language pool is the answer to "the recogniser heard Japanese in a
/// Vietnamese meeting": most ASR APIs take one language or free detection, so
/// the pool is enforced by forcing the request when only one language is
/// selected and by refusing transcripts whose script is outside it.
void main() {
  group('providerLanguageCode for local models', () {
    test('a Vietnamese-only model can only be asked for Vietnamese', () {
      final options = SherpaOnnxAsrOptions(
        id: 'local',
        modelId: 'gipformer1.5-68m-rnnt-vi-int8',
      );
      expect(providerLanguageCode(options, 'vi'), 'vi');
      expect(providerLanguageCode(options, 'en'), isNull);
      expect(providerLanguageCode(options, 'zh'), isNull);
      expect(poolableLanguages(options), ['vi']);
    });

    test('the zh/en bundles still claim their two languages', () {
      final options = SherpaOnnxAsrOptions(
        id: 'local',
        modelId: 'paraformer-zh-small-2024-03-09',
      );
      expect(poolableLanguages(options), ['en', 'zh']);
      expect(providerLanguageCode(options, 'vi'), isNull);
    });

    test('an unknown local model falls back to the bundle default', () {
      final options = SherpaOnnxAsrOptions(id: 'local', modelId: 'gone');
      expect(poolableLanguages(options), ['en', 'zh']);
    });
  });

  group('detectTranscriptLanguage', () {
    test('leaves plain Latin ambiguous', () {
      expect(detectTranscriptLanguage('Book a table for four'), isNull);
      expect(detectTranscriptLanguage('cho toi mot ban bon nguoi'), isNull);
    });

    test('recognises Vietnamese by its own letters', () {
      expect(detectTranscriptLanguage('Cho tôi một bàn bốn người'), 'vi');
      expect(detectTranscriptLanguage('Đặt bàn lúc bảy giờ'), 'vi');
    });

    test('separates Chinese from Japanese and Korean', () {
      expect(detectTranscriptLanguage('我想订一张四人桌'), 'zh');
      expect(detectTranscriptLanguage('四人用のテーブルを予約したい'), 'ja');
      expect(detectTranscriptLanguage('네 명 테이블 예약하고 싶어요'), 'ko');
      expect(detectTranscriptLanguage('Здравствуйте'), 'ru');
    });

    test('ignores an empty transcript', () {
      expect(detectTranscriptLanguage('   '), isNull);
    });
  });

  group('poolAccepts', () {
    const pool = ['en', 'vi', 'zh'];

    test('accepts every script the pool covers', () {
      expect(poolAccepts(pool, 'Book a table'), isTrue);
      expect(poolAccepts(pool, 'Cho tôi một bàn'), isTrue);
      expect(poolAccepts(pool, '我想订位'), isTrue);
    });

    test('refuses a script the pool does not cover', () {
      expect(poolAccepts(pool, '四人用のテーブルを予約'), isFalse);
      expect(poolAccepts(pool, '네 명 테이블'), isFalse);
      expect(poolAccepts(pool, 'Здравствуйте'), isFalse);
    });

    test('a pool without Chinese refuses a Chinese transcript', () {
      expect(poolAccepts(const ['en', 'vi'], '我想订位'), isFalse);
    });

    test('kana wins over the shared Han characters', () {
      // A Japanese sentence is full of Han characters too; kana is checked
      // first so it is not mistaken for Chinese and let through.
      // Han-only text is indistinguishable; as soon as kana appears it is not
      // Chinese any more and must not be translated as one.
      expect(detectTranscriptLanguage('予約'), 'zh');
      expect(poolAccepts(const ['zh'], '予約'), isTrue);
      expect(poolAccepts(const ['en', 'zh'], '予約したい'), isFalse);
    });
  });

  group('providerLanguageCode', () {
    AsrServiceOptions groq() =>
        AudioTranscriptionAsrOptions(kind: AsrServiceKind.groq, apiKey: 'x');

    test('a Groq/Whisper service can be told any of the three', () {
      expect(providerLanguageCode(groq(), 'vi'), 'vi');
      expect(providerLanguageCode(groq(), 'zh'), 'zh');
      expect(providerLanguageCode(groq(), 'en'), 'en');
    });

    test('DeepSeek transcription has no language field at all', () {
      final options = AudioTranscriptionAsrOptions(
        kind: AsrServiceKind.deepseek,
        apiKey: 'x',
      );
      expect(providerLanguageCode(options, 'vi'), isNull);
    });

    test('Paraformer cannot be asked for Vietnamese', () {
      final options = DashScopeAsrOptions(apiKey: 'x');
      expect(providerLanguageCode(options, 'zh'), 'zh');
      expect(providerLanguageCode(options, 'vi'), isNull);
      expect(poolableLanguages(options), ['en', 'zh']);
    });

    test('Volcengine expects locale-shaped codes', () {
      final options = VolcengineAsrOptions(apiKey: 'k');
      expect(providerLanguageCode(options, 'zh'), 'zh-CN');
      expect(providerLanguageCode(options, 'vi'), 'vi-VN');
    });
  });

  group('withLanguage', () {
    test('rewrites the single language the request carries', () {
      final options = AudioTranscriptionAsrOptions(
        kind: AsrServiceKind.groq,
        apiKey: 'x',
      );
      final vietnamese =
          withLanguage(options, 'vi') as AudioTranscriptionAsrOptions;
      expect(vietnamese.language, 'vi');
      expect(
        options.language,
        isNot('vi'),
        reason: 'the original is untouched',
      );
    });
  });

  group('sanitize', () {
    test('keeps the canonical order and drops unknown codes', () {
      expect(InterpreterLanguagePool.sanitize(['zh', 'xx', 'en']), [
        'en',
        'zh',
      ]);
    });

    test('never returns an empty pool', () {
      expect(InterpreterLanguagePool.sanitize(const []), ['en', 'vi', 'zh']);
    });
  });
}
