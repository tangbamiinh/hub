import 'interpreter_turn.dart';

/// The instruction the interpreter sends with every sentence it translates.
///
/// It is deliberately not the prompt from the text translation page: that one
/// is tuned for documents, may carry the user's own edits, and ends in a
/// "translate the source_text section" request. Spoken output has different
/// rules -- one line, nothing to read aloud but the translation itself.
const String interpreterPrompt =
    '''You are interpreting speech in a live conversation.
Translate the utterance inside <source_text> from {source_lang} into {target_lang}.
Return only the translation, on one line: no quotes, no notes, no explanations, no transliteration.
Keep names, numbers, units and technical terms as they were said.
If the utterance is already in {target_lang}, repeat it unchanged.
<source_text>
{source_text}
</source_text>''';

/// Fixed English names, so the prompt reads the same whatever the app language
/// is set to. A model that has to map "越南语" onto its own vocabulary is one
/// more place for the two sides to disagree.
String promptLanguageName(String code) {
  return switch (code) {
    'en' => 'English',
    'vi' => 'Vietnamese',
    'zh' => 'Chinese',
    'zh-Hant' || 'zh_Hant' => 'Traditional Chinese',
    'ja' => 'Japanese',
    'ko' => 'Korean',
    'ru' => 'Russian',
    'fr' => 'French',
    'de' => 'German',
    'es' => 'Spanish',
    'th' => 'Thai',
    'ar' => 'Arabic',
    'auto' || '' => 'the source language',
    _ => code,
  };
}

final RegExp _placeholder = RegExp(
  r'\{(source_text|source_lang|target_lang)\}',
);

/// Fills the prompt template in a single pass.
///
/// Chained `replaceAll` calls would re-scan what they just inserted, so a
/// speaker who literally says "{target_lang}" would have their words rewritten
/// into a language name.
String renderInterpreterPrompt(
  String template, {
  required String sourceText,
  required String sourceLanguage,
  required String targetLanguage,
}) {
  final values = <String, String>{
    'source_text': sourceText,
    'source_lang': promptLanguageName(sourceLanguage),
    'target_lang': promptLanguageName(targetLanguage),
  };
  return template.replaceAllMapped(
    _placeholder,
    (match) => values[match.group(1)] ?? match.group(0)!,
  );
}

/// How much of each turn the context block spends on the two language labels,
/// newlines and separators. Counted against the character budget, so the block
/// cannot quietly outgrow it.
const int _turnOverhead = 40;

/// The earlier turns that ride along as context, oldest first.
///
/// Walks backwards so the nearest turns win, skips anything without a usable
/// translation, and truncates the turn that would overflow the budget instead
/// of discarding the whole context: one long sentence should not cost the
/// translator every name mentioned before it.
List<InterpreterTurn> selectInterpreterContext(
  List<InterpreterTurn> turns, {
  required InterpreterTurn current,
  required int maxTurns,
  required int maxCharacters,
}) {
  if (maxTurns <= 0 || maxCharacters <= 0) return const <InterpreterTurn>[];
  final picked = <InterpreterTurn>[];
  var budget = maxCharacters;
  for (var i = turns.length - 1; i >= 0 && picked.length < maxTurns; i--) {
    final candidate = turns[i];
    if (identical(candidate, current)) continue;
    if (candidate.failed || candidate.target.trim().isEmpty) continue;
    final cost = candidate.source.length + candidate.target.trim().length;
    if (cost + _turnOverhead > budget) {
      final room = budget - _turnOverhead;
      if (room < 120) break;
      picked.insert(0, _truncated(candidate, room));
      break;
    }
    budget -= cost + _turnOverhead;
    picked.insert(0, candidate);
  }
  return picked;
}

InterpreterTurn _truncated(InterpreterTurn turn, int room) {
  final target = turn.target.trim();
  final source = _cut(turn.source, room ~/ 2);
  return InterpreterTurn(
    id: turn.id,
    source: source,
    sourceLanguage: turn.sourceLanguage,
    targetLanguage: turn.targetLanguage,
    target: _cut(target, room - source.length),
  );
}

String _cut(String text, int limit) {
  if (limit <= 0) return '';
  if (text.length <= limit) return text;
  return '${text.substring(0, limit)}…';
}

/// The chat messages for one interpretation.
///
/// Earlier turns travel as a system message, never inside the user message:
/// the prompt ends by asking for the `<source_text>` section, so anything else
/// in that message risks being translated too. The block carries both
/// languages of every past turn, which is what keeps names and terminology
/// stable when the pair swaps direction.
List<Map<String, String>> buildInterpreterMessages({
  required String prompt,
  required List<InterpreterTurn> recent,
}) {
  if (recent.isEmpty) {
    return <Map<String, String>>[
      {'role': 'user', 'content': prompt},
    ];
  }
  final block = StringBuffer()
    ..writeln(
      'Earlier turns from the same live interpretation session, oldest first.',
    )
    ..writeln(
      'Use them only for terminology, names, pronouns and register. '
      'Translate nothing from this block and do not mention it.',
    )
    ..writeln('<recent_turns>');
  for (final turn in recent) {
    block.writeln('${promptLanguageName(turn.sourceLanguage)}: ${turn.source}');
    block.writeln(
      '${promptLanguageName(turn.targetLanguage)}: ${turn.target.trim()}',
    );
  }
  block.write('</recent_turns>');
  return <Map<String, String>>[
    {'role': 'system', 'content': block.toString()},
    {'role': 'user', 'content': prompt},
  ];
}

/// Splits a streaming translation into speakable sentences.
///
/// The point is latency: waiting for the whole reply before opening the voice
/// leaves the listener in silence for as long as the model takes to finish.
/// A sentence is released as soon as its terminator arrives, and a stream that
/// never sends one still flushes on [flush].
class SentenceChunker {
  SentenceChunker({this.minimumLength = 8});

  /// Shortest fragment worth speaking on its own. Below this a stray "OK."
  /// would start a voice that is still being fed the rest of the sentence.
  final int minimumLength;

  final StringBuffer _pending = StringBuffer();

  static const Set<String> _terminators = {
    '.',
    '!',
    '?',
    '…',
    '。',
    '！',
    '？',
    ';',
    '；',
  };

  /// CJK sentences do not put a space after their terminator ("。下一句"), so
  /// these end a sentence wherever they appear. Latin terminators still need a
  /// space or the buffer edge so "3.5" and "e.g." stay intact.
  static const Set<String> _cjkTerminators = {'。', '！', '？', '；', '…'};

  /// Adds a delta and returns whatever complete sentences it finished.
  List<String> add(String delta) {
    _pending.write(delta);
    return _drain();
  }

  /// Returns the unfinished tail, if it is long enough to speak.
  List<String> flush() {
    final rest = _pending.toString().trim();
    _pending.clear();
    return rest.isEmpty ? const <String>[] : <String>[rest];
  }

  List<String> _drain() {
    final text = _pending.toString();
    final out = <String>[];
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      if (!_terminators.contains(text[i])) continue;
      final cjk = _cjkTerminators.contains(text[i]);
      // A terminator only ends a sentence when a space or the buffer edge
      // follows it, so "3.5" and "e.g." stay intact. CJK terminators always
      // end a sentence because the next sentence starts with no space.
      final last = i + 1 >= text.length;
      final spaced = !last && text[i + 1] == ' ';
      if (!cjk && !last && !spaced) continue;
      final piece = text.substring(start, i + 1).trim();
      if (piece.length < minimumLength) continue;
      out.add(piece);
      start = i + 1;
      while (start < text.length && text[start] == ' ') {
        start++;
      }
      i = start - 1;
    }
    if (start > 0) {
      _pending
        ..clear()
        ..write(text.substring(start));
    }
    return out;
  }
}
