import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../../models/media_provider.dart';

/// One generation request, already normalised from tool arguments.
class MediaRequest {
  const MediaRequest({
    required this.prompt,
    this.aspectRatio = '1:1',
    this.resolution = '',
    this.count = 1,
    this.seed,
    this.durationSeconds = 0,
    this.style = '',
    this.lyrics = '',
    this.firstFramePath,
    this.previousOutputPath,
  });

  final String prompt;
  final String aspectRatio;

  /// Explicit `WxH`, or empty to derive from [aspectRatio].
  final String resolution;
  final int count;
  final int? seed;
  final int durationSeconds;
  final String style;
  final String lyrics;
  final String? firstFramePath;

  /// Last generated file of the same kind, when a provider can edit/extend.
  final String? previousOutputPath;

  /// `WxH` for the provider, snapped down to a multiple of [granularity].
  ///
  /// vLLM-Omni rejects canvases that are not multiples of 32; image providers
  /// accept the same numbers, so one helper serves both.
  String canvas({int granularity = 32, String fallback = '1024x1024'}) {
    final explicit = _parseSize(resolution);
    if (explicit != null) {
      return '${_snap(explicit.$1, granularity)}x${_snap(explicit.$2, granularity)}';
    }
    final derived = _aspectToCanvas(aspectRatio);
    if (derived == null) return fallback;
    return '${_snap(derived.$1, granularity)}x${_snap(derived.$2, granularity)}';
  }
}

/// Provider-side failure with a message that is safe to show the model.
class MediaProviderException implements Exception {
  MediaProviderException(this.message, {this.statusCode, this.hint});

  final String message;
  final int? statusCode;

  /// Actionable follow-up, e.g. "this provider speaks a different protocol".
  final String? hint;

  @override
  String toString() => hint == null ? message : '$message ($hint)';
}

/// Adapter contract. Implementations must accept an injected [http.Client] so
/// every request shape is testable with `MockClient`.
abstract class MediaProviderAdapter {
  MediaProviderAdapter(this.options, {http.Client? client})
    : client = client ?? http.Client();

  final MediaProviderOptions options;
  final http.Client client;

  MediaKind get kind;

  /// Runs the request and writes resulting files under [outputDir].
  ///
  /// Returns `status: running` when [maxWait] expires but the server-side job
  /// is still alive; the caller reports that honestly instead of blocking
  /// forever.
  Future<MediaResult> generate(
    MediaRequest request, {
    required Directory outputDir,
    Duration maxWait = const Duration(minutes: 4),
  });

  String get providerName =>
      options.name.trim().isEmpty ? options.type : options.name;

  /// Joins [path] onto [baseUrl] without duplicating `/v1`-style prefixes.
  Uri endpoint(String path, {Map<String, String>? query}) {
    final base = options.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final normalized = path.startsWith('/') ? path : '/$path';
    return Uri.parse('$base$normalized').replace(queryParameters: query);
  }

  Map<String, String> get jsonHeaders => <String, String>{
    'Authorization': 'Bearer ${options.apiKey}',
    'Content-Type': 'application/json',
  };

  /// Maps a non-2xx response onto a [MediaProviderException].
  ///
  /// A 404 shaped like `{"detail":"Not Found"}` is what a MiniMax-style path
  /// returns from a vLLM-Omni server (and the reverse), so it gets an explicit
  /// hint instead of a bare status code.
  MediaProviderException errorFor(http.Response response, String action) {
    String detail;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final raw = decoded['error'];
        detail = switch (raw) {
          String() => raw,
          {'message': final Object message} => message.toString(),
          _ => decoded['detail']?.toString() ?? '',
        };
      } else {
        detail = '';
      }
    } catch (_) {
      detail = '';
    }
    if (detail.trim().isEmpty) {
      detail = response.body.trim();
    }
    if (detail.length > 400) {
      detail = '${detail.substring(0, 400)}…';
    }
    final hint = response.statusCode == 404
        ? 'the endpoint does not exist on this server — check that the provider '
              'type matches the protocol the server speaks'
        : null;
    return MediaProviderException(
      detail.isEmpty
          ? '$action failed with HTTP ${response.statusCode}'
          : '$action failed (HTTP ${response.statusCode}): $detail',
      statusCode: response.statusCode,
      hint: hint,
    );
  }

  /// Downloads [url] into [outputDir] and returns the written file.
  Future<File> download(
    String url,
    Directory outputDir,
    String fileName, {
    String? bearer,
  }) async {
    final uri = Uri.parse(url);
    final response = await _retryTransport(
      () => client.get(
        uri,
        headers: bearer == null
            ? null
            : <String, String>{'Authorization': 'Bearer $bearer'},
      ),
      label: 'the download host',
      jobId: uri.pathSegments.isEmpty ? url : uri.pathSegments.last,
      attempts: 4,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw errorFor(response, 'download');
    }
    await outputDir.create(recursive: true);
    final file = File('${outputDir.path}/$fileName');
    await file.writeAsBytes(response.bodyBytes, flush: true);
    return file;
  }

  /// Runs [send] until it answers, tolerating short network outages.
  ///
  /// A render that took ten minutes must not be lost because the phone lost
  /// DNS for a second — that is exactly what killed the first real device run.
  /// Only [attempts] consecutive transport failures are reported, and the hint
  /// keeps the job id so the finished clip can still be fetched later.
  Future<http.Response> _retryTransport(
    Future<http.Response> Function() send, {
    required String label,
    required String jobId,
    int attempts = 15,
  }) async {
    Object? last;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        return await send();
      } on Exception catch (error) {
        last = error;
        if (attempt == attempts) break;
        await Future<void>.delayed(
          Duration(seconds: math.min(30, 2 * attempt)),
        );
      }
    }
    throw MediaProviderException(
      'lost contact with $label while job $jobId was in flight: $last',
      hint: 'the job keeps running on the server — retry later',
    );
  }

  /// Guarded GET used by every job-based provider while polling.
  Future<http.Response> poll(
    Uri url, {
    required String label,
    required String jobId,
  }) => _retryTransport(
    () => client
        .get(
          url,
          headers: <String, String>{
            'Authorization': 'Bearer ${options.apiKey}',
          },
        )
        .timeout(const Duration(seconds: 60)),
    label: label,
    jobId: jobId,
  );

  /// Motion-jpeg/audio sniffing is overkill here: the provider tells us the
  /// mime, and the extension is derived from it.
  static String extensionFor(String mime, MediaKind kind) {
    final lower = mime.toLowerCase();
    if (lower.contains('png')) return 'png';
    if (lower.contains('jpeg') || lower.contains('jpg')) return 'jpg';
    if (lower.contains('webp')) return 'webp';
    if (lower.contains('mp4')) return 'mp4';
    if (lower.contains('webm')) return 'webm';
    if (lower.contains('wav')) return 'wav';
    if (lower.contains('flac')) return 'flac';
    if (lower.contains('mpeg') || lower.contains('mp3')) return 'mp3';
    return switch (kind) {
      MediaKind.image => 'png',
      MediaKind.video => 'mp4',
      MediaKind.music => 'mp3',
    };
  }

  static String defaultMimeFor(MediaKind kind) => switch (kind) {
    MediaKind.image => 'image/png',
    MediaKind.video => 'video/mp4',
    MediaKind.music => 'audio/mpeg',
  };
}

(int, int)? _parseSize(String raw) {
  final match = RegExp(
    r'^(\d{2,5})\s*[x×]\s*(\d{2,5})$',
  ).firstMatch(raw.trim());
  if (match == null) return null;
  return (int.parse(match.group(1)!), int.parse(match.group(2)!));
}

(int, int)? _aspectToCanvas(String raw) {
  final match = RegExp(
    r'^(\d{1,2})\s*[:/]\s*(\d{1,2})$',
  ).firstMatch(raw.trim());
  if (match == null) return null;
  final w = int.parse(match.group(1)!);
  final h = int.parse(match.group(2)!);
  if (w <= 0 || h <= 0) return null;
  const base = 1024;
  if (w == h) return (base, base);
  if (w > h) return (base, math.max(320, (base * h / w).round()));
  return (math.max(320, (base * w / h).round()), base);
}

int _snap(int value, int granularity) {
  final snapped = (value ~/ granularity) * granularity;
  return snapped < granularity ? granularity : snapped;
}
