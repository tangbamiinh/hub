import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/asr/asr_service_options.dart';
import '../../../core/services/asr/sherpa_model_manager.dart';

/// The languages the interpreter is allowed to hear.
///
/// Recognition itself stays with the provider: most ASR APIs take a *single*
/// language or free auto-detection, and only a few take a real list (Qwen-Audio
/// `language_hints`, ElevenLabs `secondary_language_codes`, OpenAI
/// `gpt-transcribe` `languages[]`). So the pool is enforced in two places that
/// every provider honours:
///
/// 1. a pool of one is pushed into the request as a forced language;
/// 2. a transcript whose script is clearly outside the pool is dropped before
///    it reaches the translator -- Whisper hallucinating Chinese on a noisy
///    Vietnamese sentence is the failure this exists for.
class InterpreterLanguagePool {
  static const String _key = 'interpreter_language_pool_v1';

  /// The three languages the feature is built around.
  static const List<String> all = ['en', 'vi', 'zh'];

  static const List<String> defaults = all;

  static List<String> sanitize(Iterable<String> codes) {
    final kept = <String>[
      for (final code in all)
        if (codes.contains(code)) code,
    ];
    return kept.isEmpty ? List<String>.of(defaults) : kept;
  }

  static Future<List<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(_key);
    if (saved == null) return List<String>.of(defaults);
    return sanitize(saved);
  }

  static Future<void> save(List<String> codes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, sanitize(codes));
  }
}

/// The code the provider expects for a pool language, or null when that
/// provider cannot recognise it at all.
///
/// Sources: DashScope Paraformer `language_hints` (zh/en/ja/yue/ko/de/fr/ru, no
/// Vietnamese), MiMo and StepFun (zh/en only), Qwen-Audio (zh/en/vi),
/// Volcengine (`zh-CN`/`en-US`/`vi-VN`), Groq/Mistral/ElevenLabs (`en`/`vi`/`zh`).
String? providerLanguageCode(AsrServiceOptions options, String code) {
  switch (options) {
    case SherpaOnnxAsrOptions(:final modelId):
      // Local models differ: the zh/en bundles hear two languages, Gipformer
      // hears Vietnamese only and returns nonsense for anything else. Follow
      // the selected model, not the provider.
      final languages =
          SherpaModelCatalog.byId(modelId)?.languages ?? const ['zh', 'en'];
      return languages.contains(code) ? code : null;
    case DashScopeAsrOptions():
      return switch (code) {
        'zh' => 'zh',
        'en' => 'en',
        _ => null,
      };
    case QwenAudioAsrOptions():
      return switch (code) {
        'zh' => 'zh',
        'en' => 'en',
        'vi' => 'vi',
        _ => null,
      };
    case VolcengineAsrOptions():
      return switch (code) {
        'zh' => 'zh-CN',
        'en' => 'en-US',
        'vi' => 'vi-VN',
        _ => null,
      };
    case MimoAsrOptions():
    case StepAsrOptions():
      return switch (code) {
        'zh' => 'zh',
        'en' => 'en',
        _ => null,
      };
    case AudioTranscriptionAsrOptions(:final kind):
      if (kind == AsrServiceKind.deepseek) return null; // no language field
      return InterpreterLanguagePool.all.contains(code) ? code : null;
    case OpenAiRealtimeAsrOptions():
      return InterpreterLanguagePool.all.contains(code) ? code : null;
    default:
      return null;
  }
}

/// Which of the three the configured service can actually be told to hear.
List<String> poolableLanguages(AsrServiceOptions options) => [
  for (final code in InterpreterLanguagePool.all)
    if (providerLanguageCode(options, code) != null) code,
];

AsrServiceOptions withLanguage(AsrServiceOptions options, String code) {
  return switch (options) {
    SherpaOnnxAsrOptions() => options.copyWith(language: code),
    DashScopeAsrOptions() => options.copyWith(language: code),
    QwenAudioAsrOptions() => options.copyWith(language: code),
    VolcengineAsrOptions() => options.copyWith(language: code),
    MimoAsrOptions() => options.copyWith(language: code),
    StepAsrOptions() => options.copyWith(language: code),
    AudioTranscriptionAsrOptions() => options.copyWith(language: code),
    OpenAiRealtimeAsrOptions() => options.copyWith(language: code),
    _ => options,
  };
}

final RegExp _han = RegExp(r'[\u3400-\u4dbf\u4e00-\u9fff]');
final RegExp _kana = RegExp(r'[\u3040-\u30ff]');
final RegExp _hangul = RegExp(r'[\uac00-\ud7af]');
final RegExp _cyrillic = RegExp(r'[\u0400-\u04ff]');
final RegExp _thai = RegExp(r'[\u0e00-\u0e7f]');
final RegExp _arabic = RegExp(r'[\u0600-\u06ff]');
final RegExp _vietnamese = RegExp(
  r'[\u0102\u0103\u0110\u0111\u01a0\u01a1\u01af\u01b0\u00c2\u00e2\u00ca\u00ea\u00d4\u00f4'
  r'\u1ea0-\u1ef9]',
);

/// Best-effort script detection for a transcript.
///
/// Returns null when the answer is genuinely ambiguous: plain Latin text is
/// English or unaccented Vietnamese and only the provider knows which.
String? detectTranscriptLanguage(String text) {
  if (text.trim().isEmpty) return null;
  if (_kana.hasMatch(text)) return 'ja';
  if (_hangul.hasMatch(text)) return 'ko';
  if (_han.hasMatch(text)) return 'zh';
  if (_cyrillic.hasMatch(text)) return 'ru';
  if (_thai.hasMatch(text)) return 'th';
  if (_arabic.hasMatch(text)) return 'ar';
  if (_vietnamese.hasMatch(text)) return 'vi';
  return null;
}

/// Whether a transcript may be translated.
///
/// Ambiguous text (no script marker) is always accepted; a clear script the
/// pool does not contain is refused, which is what stops a stray Chinese
/// sentence from being spoken back in the middle of a Vietnamese meeting.
bool poolAccepts(List<String> pool, String text) {
  final detected = detectTranscriptLanguage(text);
  if (detected == null) return true;
  return pool.contains(detected);
}
