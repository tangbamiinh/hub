import 'dart:convert';

/// The three kinds of media the fork can generate in a chat turn.
enum MediaKind {
  image('image'),
  video('video'),
  music('music');

  const MediaKind(this.wireName);

  final String wireName;

  static MediaKind? fromWireName(String? value) {
    final normalized = value?.trim().toLowerCase();
    for (final kind in MediaKind.values) {
      if (kind.wireName == normalized) return kind;
    }
    return null;
  }
}

/// One configured media provider (image, video or music).
///
/// Persisted as JSON under the `media_providers_v1` preference key, the same
/// way ASR services are stored. The API key lives in that JSON — it is never
/// logged and never copied into a tool result.
class MediaProviderOptions {
  const MediaProviderOptions({
    required this.id,
    required this.name,
    required this.kind,
    required this.type,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.enabled = true,
    this.aspectRatio = '1:1',
    this.resolution = '',
    this.durationSeconds = 0,
  });

  factory MediaProviderOptions.fromJson(Map<String, dynamic> json) {
    final kind =
        MediaKind.fromWireName(json['kind']?.toString()) ?? MediaKind.image;
    return MediaProviderOptions(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      kind: kind,
      type: json['type']?.toString() ?? '',
      baseUrl: json['baseUrl']?.toString() ?? '',
      apiKey: json['apiKey']?.toString() ?? '',
      model: json['model']?.toString() ?? '',
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      aspectRatio: json['aspectRatio']?.toString() ?? '1:1',
      resolution: json['resolution']?.toString() ?? '',
      durationSeconds: _asInt(json['durationSeconds']),
    );
  }

  /// Stable identity, used to pick a provider deterministically.
  final String id;

  /// User-visible label.
  final String name;

  final MediaKind kind;

  /// Adapter id, e.g. `openai`, `aliyun`, `vllmomni`, `minimax`, `yue2`.
  final String type;

  final String baseUrl;
  final String apiKey;
  final String model;
  final bool enabled;

  /// Defaults applied when the model does not pass a parameter.
  final String aspectRatio;
  final String resolution;
  final int durationSeconds;

  bool get isConfigured =>
      baseUrl.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      model.trim().isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'kind': kind.wireName,
    'type': type,
    'baseUrl': baseUrl,
    'apiKey': apiKey,
    'model': model,
    'enabled': enabled,
    'aspectRatio': aspectRatio,
    'resolution': resolution,
    'durationSeconds': durationSeconds,
  };

  MediaProviderOptions copyWith({
    String? id,
    String? name,
    MediaKind? kind,
    String? type,
    String? baseUrl,
    String? apiKey,
    String? model,
    bool? enabled,
    String? aspectRatio,
    String? resolution,
    int? durationSeconds,
  }) {
    return MediaProviderOptions(
      id: id ?? this.id,
      name: name ?? this.name,
      kind: kind ?? this.kind,
      type: type ?? this.type,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model ?? this.model,
      enabled: enabled ?? this.enabled,
      aspectRatio: aspectRatio ?? this.aspectRatio,
      resolution: resolution ?? this.resolution,
      durationSeconds: durationSeconds ?? this.durationSeconds,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MediaProviderOptions &&
          id == other.id &&
          name == other.name &&
          kind == other.kind &&
          type == other.type &&
          baseUrl == other.baseUrl &&
          apiKey == other.apiKey &&
          model == other.model &&
          enabled == other.enabled &&
          aspectRatio == other.aspectRatio &&
          resolution == other.resolution &&
          durationSeconds == other.durationSeconds;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    kind,
    type,
    baseUrl,
    apiKey,
    model,
    enabled,
    aspectRatio,
    resolution,
    durationSeconds,
  );
}

/// One generated file.
class MediaOutput {
  const MediaOutput({
    required this.path,
    required this.mime,
    required this.kind,
    this.durationMs,
    this.width,
    this.height,
  });

  factory MediaOutput.fromJson(Map<String, dynamic> json) => MediaOutput(
    path: json['path']?.toString() ?? '',
    mime: json['mime']?.toString() ?? '',
    kind: MediaKind.fromWireName(json['kind']?.toString()) ?? MediaKind.image,
    durationMs: _asNullableInt(json['durationMs']),
    width: _asNullableInt(json['width']),
    height: _asNullableInt(json['height']),
  );

  final String path;
  final String mime;
  final MediaKind kind;
  final int? durationMs;
  final int? width;
  final int? height;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'path': path,
    'mime': mime,
    'kind': kind.wireName,
    if (durationMs != null) 'durationMs': durationMs,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
  };
}

/// Terminal (or still-running) state of one generation request.
class MediaResult {
  const MediaResult({
    required this.status,
    required this.kind,
    required this.providerName,
    required this.providerType,
    required this.model,
    this.outputs = const <MediaOutput>[],
    this.error,
    this.jobId,
    this.progress,
    this.stage,
  });

  factory MediaResult.failed({
    required MediaKind kind,
    required String providerName,
    required String providerType,
    required String model,
    required String error,
    String? jobId,
    double? progress,
    String? stage,
  }) => MediaResult(
    status: 'failed',
    kind: kind,
    providerName: providerName,
    providerType: providerType,
    model: model,
    error: error,
    jobId: jobId,
    progress: progress,
    stage: stage,
  );

  /// `succeeded`, `running` or `failed`.
  final String status;
  final MediaKind kind;
  final String providerName;
  final String providerType;
  final String model;
  final List<MediaOutput> outputs;
  final String? error;

  /// Server-side job id, present for async providers.
  final String? jobId;
  final double? progress;
  final String? stage;

  bool get succeeded => status == 'succeeded' && outputs.isNotEmpty;
  bool get running => status == 'running';

  /// Model-visible summary. Deliberately factual: it names what was generated
  /// so the model cannot claim success on a failure.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'status': status,
    'kind': kind.wireName,
    'provider': providerName,
    'provider_type': providerType,
    'model': model,
    if (jobId != null) 'job_id': jobId,
    if (progress != null) 'progress': progress,
    if (stage != null) 'stage': stage,
    if (error != null) 'error': error,
    'outputs': outputs.map((output) => output.toJson()).toList(growable: false),
  };

  String toJsonString() => jsonEncode(toJson());
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.round();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

int? _asNullableInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.round();
  return int.tryParse(value.toString());
}
