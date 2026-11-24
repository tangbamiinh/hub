import 'dart:convert';

import 'podcast_models.dart';

/// Raised when the model's script cannot be turned into turns.
class PodcastScriptException implements Exception {
  PodcastScriptException(this.message, {this.raw});

  final String message;
  final String? raw;

  @override
  String toString() => message;
}

/// Builds the one-shot prompt that turns a topic (and optional source text)
/// into a two-host dialogue.
///
/// Numbers, dates and units are requested as words: the TTS lane reads
/// "41.824" as a decimal and "4/11/2026" as a fraction, which is a defect a
/// listener hears immediately.
String buildPodcastScriptPrompt({
  required String topic,
  required List<PodcastHost> hosts,
  int minutes = 6,
  String language = 'English',
  String style = '',
  String sourceText = '',
}) {
  final lead = hosts.first.name;
  final co = hosts.length > 1 ? hosts[1].name : hosts.first.name;
  final words = (minutes * 150).clamp(200, 4000);
  final source = sourceText.trim();
  final buffer = StringBuffer()
    ..writeln('You are writing a two-host podcast episode script.')
    ..writeln()
    ..writeln('Episode topic: $topic');
  if (source.isNotEmpty) {
    buffer
      ..writeln()
      ..writeln('Source material (the episode must stay faithful to it):')
      ..writeln('---')
      ..writeln(source.length > 12000 ? source.substring(0, 12000) : source)
      ..writeln('---');
  }
  buffer
    ..writeln()
    ..writeln('Hosts: $lead (lead) and $co (co-host).')
    ..writeln('Language: $language.')
    ..writeln(
      'Target spoken length: about $minutes minutes, roughly $words words total.',
    )
    ..writeln(
      'Tone: ${style.trim().isEmpty ? 'informed, curious, conversational' : style.trim()}',
    )
    ..writeln()
    ..writeln('Rules:')
    ..writeln('- Answer with JSON only, no prose and no code fence.')
    ..writeln(
      '- Shape: {"title": "...", "turns": [{"speaker": "...", "text": "..."}]}',
    )
    ..writeln('- "speaker" is exactly "$lead" or "$co".')
    ..writeln(
      '- Each turn is one to three sentences of natural spoken dialogue.',
    )
    ..writeln(
      '- Alternate the hosts. Short reactions and follow-up questions are good.',
    )
    ..writeln(
      '- No stage directions, no sound effects, no markdown, no citations, no emoji.',
    )
    ..writeln('- Write every number, date, percentage and unit as words.')
    ..writeln('- Never invent facts that are absent from the source material.')
    ..writeln(
      '- The first turn welcomes the listener and names the episode topic.',
    );
  return buffer.toString();
}

/// Parses a model answer into [PodcastScript].
///
/// Tolerant on purpose: a compliant model still fences JSON stochastically per
/// language, answers with a bare array instead of the requested object, and
/// occasionally spells a speaker as an index. None of those should fail an
/// episode that is otherwise correct.
PodcastScript parsePodcastScript(
  String raw, {
  required List<PodcastHost> hosts,
  String fallbackTitle = '',
}) {
  final body = _extractJson(raw);
  Object? decoded;
  try {
    decoded = jsonDecode(body);
  } catch (error) {
    throw PodcastScriptException(
      'the script model did not return JSON: $error',
      raw: raw,
    );
  }

  String title = fallbackTitle;
  List<Object?> rawTurns;
  if (decoded is List) {
    rawTurns = decoded;
  } else if (decoded is Map) {
    title = (decoded['title']?.toString().trim().isNotEmpty ?? false)
        ? decoded['title'].toString().trim()
        : fallbackTitle;
    final turns = decoded['turns'] ?? decoded['script'] ?? decoded['dialog'];
    if (turns is! List) {
      throw PodcastScriptException(
        'the script JSON has no "turns" array',
        raw: raw,
      );
    }
    rawTurns = turns;
  } else {
    throw PodcastScriptException('the script JSON is not an object or array');
  }

  final turns = <PodcastTurn>[];
  for (final item in rawTurns) {
    if (item is! Map) continue;
    final text = (item['text'] ?? item['line'] ?? item['dialogue'] ?? '')
        .toString()
        .trim();
    if (text.isEmpty) continue;
    final speaker = _resolveSpeaker(
      item['speaker'] ?? item['host'] ?? item['name'],
      hosts,
      turns.length,
    );
    if (speaker == null) {
      throw PodcastScriptException(
        'unknown speaker "${item['speaker'] ?? item['host']}" in the script',
        raw: raw,
      );
    }
    turns.add(PodcastTurn(speaker: speaker, text: _stripMarkup(text)));
  }
  if (turns.isEmpty) {
    throw PodcastScriptException(
      'the script contained no spoken turns',
      raw: raw,
    );
  }
  return PodcastScript(
    title: title.trim().isEmpty
        ? _titleFromTopic(turns.first.text)
        : title.trim(),
    turns: turns,
  );
}

int? _resolveSpeaker(Object? raw, List<PodcastHost> hosts, int position) {
  if (raw == null) {
    // No speaker at all: alternate, which is what a bare transcript means.
    return position.isEven ? 0 : 1;
  }
  final value = raw.toString().trim().toLowerCase();
  for (final host in hosts) {
    if (host.name.trim().toLowerCase() == value) return host.index;
  }
  const aliases = <String, int>{
    'a': 0,
    'host a': 0,
    'host 1': 0,
    '1': 0,
    'b': 1,
    'host b': 1,
    'host 2': 1,
    '2': 1,
  };
  if (aliases.containsKey(value)) return aliases[value];
  final parsed = int.tryParse(value);
  if (parsed != null && parsed >= 1 && parsed <= hosts.length) {
    return hosts[parsed - 1].index;
  }
  // A model that emits `person1` / `person2` (the podcastfy convention).
  final person = RegExp(r'^(?:person|speaker)[\s_-]?(\d)$').firstMatch(value);
  if (person != null) {
    final index = int.parse(person.group(1)!) - 1;
    if (index >= 0 && index < hosts.length) return hosts[index].index;
  }
  return null;
}

/// Strips markdown emphasis and bracketed stage directions the prompt forbade.
String _stripMarkup(String text) => text
    .replaceAll(RegExp(r'\[[^\]]{0,60}\]'), ' ')
    .replaceAll(RegExp(r'[*_`#]+'), '')
    .replaceAll(RegExp(r'\s{2,}'), ' ')
    .trim();

String _titleFromTopic(String firstTurn) {
  final sentence = firstTurn.split(RegExp(r'[.!?]')).first.trim();
  if (sentence.isEmpty) return 'Podcast';
  return sentence.length <= 70 ? sentence : '${sentence.substring(0, 67)}…';
}

/// Finds the JSON payload inside a fenced or chatty answer.
String _extractJson(String raw) {
  var text = raw.trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence.group(1)!.trim();
  if (text.startsWith('[') || text.startsWith('{')) return text;
  final start = text.indexOf('{');
  final arrayStart = text.indexOf('[');
  final from = start < 0
      ? arrayStart
      : (arrayStart < 0 ? start : (start < arrayStart ? start : arrayStart));
  if (from < 0) return text;
  final closing = text[from] == '{' ? '}' : ']';
  final end = text.lastIndexOf(closing);
  if (end <= from) return text;
  return text.substring(from, end + 1);
}

/// Groups consecutive turns by speaker up to [maxCharacters], so the TTS lane
/// makes one request per ~300+ characters instead of one per line.
///
/// Measured on the local OmniVoice lane: per-line calls run at RTF ~1.4 because
/// fixed overhead dominates; batching at 300+ characters brings it to ~0.75.
/// The batch is also the chapter granularity, which is why the budget stays
/// small enough to keep chapters meaningful.
List<PodcastTurn> batchTurns(
  List<PodcastTurn> turns, {
  int maxCharacters = 360,
}) {
  final out = <PodcastTurn>[];
  for (final turn in turns) {
    if (out.isNotEmpty &&
        out.last.speaker == turn.speaker &&
        out.last.length + turn.length + 1 <= maxCharacters) {
      out[out.length - 1] = PodcastTurn(
        speaker: turn.speaker,
        text: '${out.last.text} ${turn.text}',
      );
      continue;
    }
    out.add(turn);
  }
  return out;
}
