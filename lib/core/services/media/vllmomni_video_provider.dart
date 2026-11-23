import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../../models/media_provider.dart';
import 'media_provider.dart';

/// vLLM-Omni video adapter (`POST /videos`, `GET /videos/{id}`,
/// `GET /videos/{id}/content`).
///
/// This is the protocol self-hosted Wan / MiniMax-H3 servers speak. Cloud
/// MiniMax uses a different one — see [MiniMaxVideoProvider].
class VllmOmniVideoProvider extends MediaProviderAdapter {
  VllmOmniVideoProvider(super.options, {super.client});

  static const int defaultFps = 24;

  /// Lane steps cached after the first probe; 0 = server default.
  int? _laneSteps;

  /// Steps the loaded lane advertises, or 0 when the server has no `/lanes`.
  ///
  /// A FastH3 lane refuses every step count but 4 (`FastH3 is a four-step
  /// student and requires num_inference_steps=4`), and the front door publishes
  /// which lane is live, so ask once instead of hardcoding 4 and silently
  /// degrading a 50-step base lane.
  Future<int> _stepsForLane() async {
    final cached = _laneSteps;
    if (cached != null) return cached;
    var steps = 0;
    try {
      // The front door publishes the lane under /v1/lanes (same base as the
      // video routes); a plain vLLM-Omni server answers 404 and is ignored.
      final probe = await client
          .get(
            endpoint('/lanes'),
            headers: <String, String>{
              'Authorization': 'Bearer ${options.apiKey}',
            },
          )
          .timeout(const Duration(seconds: 3));
      if (probe.statusCode == 200) {
        final decoded = jsonDecode(probe.body);
        final video = decoded is Map ? decoded['video'] : null;
        final raw = video is Map ? video['num_inference_steps'] : null;
        if (raw is num && raw > 0) steps = raw.toInt();
      }
    } on Exception {
      // No lane endpoint (plain vLLM-Omni): the server default applies.
    }
    return _laneSteps = steps;
  }

  @override
  MediaKind get kind => MediaKind.video;

  @override
  Future<MediaResult> generate(
    MediaRequest request, {
    required Directory outputDir,
    Duration maxWait = const Duration(minutes: 20),
  }) async {
    if (request.firstFramePath != null) {
      throw MediaProviderException(
        'vLLM-Omni text-to-video does not accept a first frame',
        hint: 'send the prompt without an image input',
      );
    }

    final canvas = _canvas(request);
    final extra = <String, dynamic>{
      'task': 't2va',
      'aspect_ratio': request.aspectRatio.trim().isEmpty
          ? '16:9'
          : request.aspectRatio.trim(),
      if (request.durationSeconds > 0) 'duration': request.durationSeconds,
    };

    final steps = await _stepsForLane();
    final form = http.MultipartRequest('POST', endpoint('/videos'))
      ..headers['Authorization'] = 'Bearer ${options.apiKey}'
      ..fields['model'] = options.model
      ..fields['prompt'] = request.prompt
      ..fields['fps'] = '$defaultFps'
      ..fields['extra_params'] = jsonEncode(extra);
    if (canvas != null) {
      form.fields['width'] = '${canvas.$1}';
      form.fields['height'] = '${canvas.$2}';
    }
    if (request.seed != null) {
      form.fields['seed'] = '${request.seed}';
    }
    if (steps > 0) {
      form.fields['num_inference_steps'] = '$steps';
    }

    http.Response created;
    try {
      final streamed = await client.send(form).timeout(maxWait);
      created = await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw MediaProviderException(
        'video submission timed out after ${maxWait.inSeconds}s',
      );
    } on SocketException catch (e) {
      throw MediaProviderException(
        'cannot reach ${options.baseUrl}: ${e.message}',
      );
    }

    if (created.statusCode < 200 || created.statusCode >= 300) {
      throw errorFor(created, 'video submission');
    }

    var task = _parseTask(jsonDecode(created.body));
    final id = task.$1;
    final deadline = DateTime.now().add(maxWait);
    final stopwatch = Stopwatch()..start();
    while (DateTime.now().isBefore(deadline)) {
      if (task.$2 == 'completed') {
        final mime = task.$4 ?? 'video/mp4';
        final ext = MediaProviderAdapter.extensionFor(mime, MediaKind.video);
        final file = await download(
          endpoint('/videos/$id/content').toString(),
          outputDir,
          'video_${DateTime.now().millisecondsSinceEpoch}.$ext',
          bearer: options.apiKey,
        );
        final duration = task.$5;
        return MediaResult(
          status: 'succeeded',
          kind: MediaKind.video,
          providerName: providerName,
          providerType: options.type,
          model: options.model,
          jobId: id,
          outputs: <MediaOutput>[
            MediaOutput(
              path: file.path,
              mime: mime,
              kind: MediaKind.video,
              durationMs: duration == null ? null : (duration * 1000).round(),
              width: canvas?.$1,
              height: canvas?.$2,
            ),
          ],
        );
      }
      if (task.$2 == 'failed' ||
          task.$2 == 'cancelled' ||
          task.$2 == 'expired') {
        throw MediaProviderException(
          task.$3?.isNotEmpty == true ? task.$3! : 'video job ${task.$2}',
          hint: 'job $id',
        );
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!DateTime.now().isBefore(deadline)) break;
      final response = await poll(
        endpoint('/videos/$id'),
        label: 'the video gateway',
        jobId: id,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw errorFor(response, 'video status');
      }
      task = _parseTask(jsonDecode(response.body));
    }

    return MediaResult(
      status: 'running',
      kind: MediaKind.video,
      providerName: providerName,
      providerType: options.type,
      model: options.model,
      jobId: id,
      progress: task.$6,
      stage: '${stopwatch.elapsed.inSeconds}s elapsed, server still rendering',
    );
  }

  /// `(id, status, error, mediaType, durationSeconds, progress)`.
  (String, String, String?, String?, double?, double?) _parseTask(
    Object? body,
  ) {
    if (body is! Map) {
      throw MediaProviderException('video provider returned a non-object body');
    }
    final id = body['id']?.toString();
    if (id == null || id.isEmpty) {
      throw MediaProviderException('video provider response has no id');
    }
    final rawStatus = body['status']?.toString().toLowerCase() ?? 'queued';
    final status = switch (rawStatus) {
      'queued' || 'pending' => 'queued',
      'in_progress' || 'processing' || 'running' => 'running',
      'completed' || 'succeeded' || 'success' => 'completed',
      'failed' || 'error' => 'failed',
      'cancelled' || 'canceled' => 'cancelled',
      'expired' => 'expired',
      _ => rawStatus,
    };
    String? error;
    final rawError = body['error'];
    if (rawError is Map) {
      error = rawError['message']?.toString() ?? rawError['code']?.toString();
    } else if (rawError != null) {
      error = rawError.toString();
    }
    final progressValue = body['progress'];
    return (
      id,
      status,
      error,
      body['media_type']?.toString(),
      _asDouble(body['duration_s']),
      progressValue is num ? progressValue.toDouble() : null,
    );
  }

  /// Short-edge tiers (`768P`) plus an aspect ratio; `WxH` passes through.
  static (int, int)? _canvas(MediaRequest request) {
    final explicit = RegExp(
      r'^(\d{2,5})\s*[x×]\s*(\d{2,5})$',
    ).firstMatch(request.resolution.trim());
    if (explicit != null) {
      final w = int.parse(explicit.group(1)!);
      final h = int.parse(explicit.group(2)!);
      return ((w ~/ 32) * 32, (h ~/ 32) * 32);
    }
    const tiers = <String, int>{
      '256p': 256,
      '480p': 480,
      '540p': 540,
      '720p': 720,
      '768p': 768,
      '1080p': 1080,
    };
    final shortEdge = tiers[request.resolution.trim().toLowerCase()];
    if (shortEdge == null) return null;
    final parts = request.aspectRatio
        .trim()
        .split(RegExp(r'[:xX]'))
        .map((part) => double.tryParse(part.trim()))
        .toList();
    var ratio = 16 / 9;
    if (parts.length == 2 &&
        parts[0] != null &&
        parts[1] != null &&
        parts[0]! > 0 &&
        parts[1]! > 0) {
      ratio = parts[0]! / parts[1]!;
    }
    final int width;
    final int height;
    if (ratio >= 1) {
      height = shortEdge;
      width = (shortEdge * ratio).round();
    } else {
      width = shortEdge;
      height = (shortEdge / ratio).round();
    }
    return (
      math.max(32, (width ~/ 32) * 32),
      math.max(32, (height ~/ 32) * 32),
    );
  }
}

double? _asDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}
