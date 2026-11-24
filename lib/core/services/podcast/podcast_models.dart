import 'dart:convert';

/// One podcast voice lane: an OpenAI-compatible `/v1/audio/speech` endpoint
/// plus the two voices the hosts speak with.
///
/// Persisted as JSON under the `podcast_providers_v1` preference key. The API
/// key lives in that JSON — it is never logged and never copied into a tool
/// result.
class PodcastProviderOptions {
  const PodcastProviderOptions({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    required this.voiceA,
    required this.voiceB,
    this.enabled = true,
    this.sampleRate = 24000,
    this.gapMs = 260,
  });

  factory PodcastProviderOptions.fromJson(Map<String, dynamic> json) =>
      PodcastProviderOptions(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        baseUrl: json['baseUrl']?.toString() ?? '',
        apiKey: json['apiKey']?.toString() ?? '',
        model: json['model']?.toString() ?? 'tts-1',
        voiceA: json['voiceA']?.toString() ?? 'alloy',
        voiceB: json['voiceB']?.toString() ?? 'onyx',
        enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
        sampleRate: _asInt(json['sampleRate'], 24000),
        gapMs: _asInt(json['gapMs'], 260),
      );

  /// Stable identity, used to pick a provider deterministically.
  final String id;

  /// User-visible label.
  final String name;
  final String baseUrl;
  final String apiKey;
  final String model;

  /// Voice id for host A (the lead) and host B (the co-host).
  final String voiceA;
  final String voiceB;

  final bool enabled;

  /// Fallback rate for a server that answers headerless PCM.
  final int sampleRate;

  /// Silence inserted between two turns, in milliseconds.
  final int gapMs;

  bool get isConfigured =>
      baseUrl.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      model.trim().isNotEmpty;

  String voiceFor(int speaker) => speaker == 0 ? voiceA : voiceB;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'apiKey': apiKey,
    'model': model,
    'voiceA': voiceA,
    'voiceB': voiceB,
    'enabled': enabled,
    'sampleRate': sampleRate,
    'gapMs': gapMs,
  };
}

/// A host of the generated episode. [index] is the speaker id used by turns.
class PodcastHost {
  const PodcastHost({required this.index, required this.name});

  final int index;
  final String name;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'index': index,
    'name': name,
  };
}

/// One line of the script, already mapped to a [PodcastHost.index].
class PodcastTurn {
  const PodcastTurn({required this.speaker, required this.text});

  final int speaker;
  final String text;

  int get length => text.length;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'speaker': speaker,
    'text': text,
  };
}

/// The whole script: an episode title plus its spoken turns.
class PodcastScript {
  const PodcastScript({required this.title, required this.turns});

  final String title;
  final List<PodcastTurn> turns;

  int get characters => turns.fold(0, (sum, turn) => sum + turn.length);

  /// Rough spoken length at ~150 words per minute.
  Duration get estimatedDuration =>
      Duration(seconds: (characters / 5 / 150 * 60).round());
}

/// A seekable marker in the stitched file: where a turn starts in the audio.
class PodcastChapter {
  const PodcastChapter({
    required this.startMs,
    required this.speaker,
    required this.text,
  });

  factory PodcastChapter.fromJson(Map<String, dynamic> json) => PodcastChapter(
    startMs: _asInt(json['startMs'], 0),
    speaker: _asInt(json['speaker'], 0),
    text: json['text']?.toString() ?? '',
  );

  final int startMs;
  final int speaker;
  final String text;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'startMs': startMs,
    'speaker': speaker,
    'text': text,
  };
}

/// Tool-result contract for `generate_podcast`.
///
/// A JSON string in the existing tool part, so a reopened chat renders the
/// same card without re-synthesising anything.
class PodcastResult {
  const PodcastResult({
    required this.status,
    this.title = '',
    this.providerName = '',
    this.model = '',
    this.path = '',
    this.mime = '',
    this.durationMs,
    this.chapters = const <PodcastChapter>[],
    this.hosts = const <PodcastHost>[],
    this.turnCount = 0,
    this.error = '',
    this.warning = '',
  });

  factory PodcastResult.failed({String providerName = '', String error = ''}) =>
      PodcastResult(
        status: 'failed',
        providerName: providerName,
        error: error.isEmpty ? 'podcast generation failed' : error,
      );

  factory PodcastResult.fromJson(Map<String, dynamic> json) {
    final chapters = json['chapters'];
    final hosts = json['hosts'];
    return PodcastResult(
      status: json['status']?.toString() ?? 'failed',
      title: json['title']?.toString() ?? '',
      providerName: json['provider']?.toString() ?? '',
      model: json['model']?.toString() ?? '',
      path: json['path']?.toString() ?? '',
      mime: json['mime']?.toString() ?? '',
      durationMs: json['durationMs'] is int ? json['durationMs'] as int : null,
      chapters: chapters is List
          ? chapters
                .whereType<Map>()
                .map(
                  (e) => PodcastChapter.fromJson(Map<String, dynamic>.from(e)),
                )
                .toList(growable: false)
          : const <PodcastChapter>[],
      hosts: hosts is List
          ? hosts
                .whereType<Map>()
                .map(
                  (e) => PodcastHost(
                    index: _asInt(e['index'], 0),
                    name: e['name']?.toString() ?? '',
                  ),
                )
                .toList(growable: false)
          : const <PodcastHost>[],
      turnCount: _asInt(json['turns'], 0),
      error: json['error']?.toString() ?? '',
      warning: json['warning']?.toString() ?? '',
    );
  }

  /// `succeeded` or `failed`. TTS is synchronous per turn, so there is no
  /// `running` state to resume.
  final String status;
  final String title;
  final String providerName;
  final String model;
  final String path;
  final String mime;
  final int? durationMs;
  final List<PodcastChapter> chapters;
  final List<PodcastHost> hosts;
  final int turnCount;
  final String error;

  /// Non-fatal honesty flag, e.g. the server answered headerless PCM.
  final String warning;

  bool get succeeded => status == 'succeeded';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'status': status,
    'kind': 'podcast',
    'title': title,
    'provider': providerName,
    'model': model,
    if (path.isNotEmpty) 'path': path,
    if (mime.isNotEmpty) 'mime': mime,
    if (durationMs != null) 'durationMs': durationMs,
    'turns': turnCount,
    'hosts': hosts.map((e) => e.toJson()).toList(growable: false),
    if (chapters.isNotEmpty)
      'chapters': chapters.map((e) => e.toJson()).toList(growable: false),
    if (error.isNotEmpty) 'error': error,
    if (warning.isNotEmpty) 'warning': warning,
  };

  String toJsonString() => jsonEncode(toJson());
}

int _asInt(Object? value, int fallback) => switch (value) {
  int() => value,
  num() => value.round(),
  String() => int.tryParse(value) ?? fallback,
  _ => fallback,
};
