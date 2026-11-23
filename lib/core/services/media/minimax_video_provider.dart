import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../models/media_provider.dart';
import 'media_provider.dart';

/// Cloud MiniMax video adapter (`POST /video_generation`,
/// `GET /query/video_generation/{id}`).
///
/// Deliberately separate from [VllmOmniVideoProvider]: pointing this adapter at
/// a self-hosted vLLM-Omni server (or the reverse) yields
/// `404 {"detail":"Not Found"}`, which [MediaProviderAdapter.errorFor] turns
/// into an explicit protocol-mismatch hint.
class MiniMaxVideoProvider extends MediaProviderAdapter {
  MiniMaxVideoProvider(super.options, {super.client});

  @override
  MediaKind get kind => MediaKind.video;

  @override
  Future<MediaResult> generate(
    MediaRequest request, {
    required Directory outputDir,
    Duration maxWait = const Duration(minutes: 20),
  }) async {
    final body = <String, dynamic>{
      'model': options.model,
      'content': <dynamic>[
        <String, dynamic>{'type': 'text', 'text': request.prompt},
      ],
      if (request.durationSeconds > 0) 'duration': request.durationSeconds,
      if (request.resolution.trim().isNotEmpty)
        'resolution': request.resolution.trim(),
      if (request.aspectRatio.trim().isNotEmpty)
        'ratio': request.aspectRatio.trim(),
    };

    final http.Response created;
    try {
      created = await client
          .post(
            endpoint('/video_generation'),
            headers: jsonHeaders,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 90));
    } on TimeoutException {
      throw MediaProviderException('MiniMax submission timed out');
    }

    if (created.statusCode < 200 || created.statusCode >= 300) {
      throw errorFor(created, 'MiniMax video submission');
    }
    final createdJson = jsonDecode(created.body);
    final taskId = createdJson is Map
        ? (createdJson['task_id'] ?? (createdJson['task'] as Map?)?['id'])
              ?.toString()
        : null;
    if (taskId == null || taskId.isEmpty) {
      throw MediaProviderException('MiniMax response has no task_id');
    }

    final deadline = DateTime.now().add(maxWait);
    var stage = 'queued';
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 3));
      final response = await poll(
        endpoint('/query/video_generation/$taskId'),
        label: 'the MiniMax API',
        jobId: taskId,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw errorFor(response, 'MiniMax video status');
      }
      final decoded = jsonDecode(response.body);
      final task = decoded is Map && decoded['task'] is Map
          ? decoded['task'] as Map
          : (decoded is Map ? decoded : const <String, dynamic>{});
      final status = task['status']?.toString().toLowerCase() ?? 'queued';
      stage = status;
      if (status == 'succeeded' || status == 'success') {
        final content = task['content'];
        final url = content is Map ? content['url']?.toString() : null;
        if (url == null || url.isEmpty) {
          throw MediaProviderException(
            'MiniMax task succeeded without a video url',
          );
        }
        final file = await download(
          url,
          outputDir,
          'minimax_${DateTime.now().millisecondsSinceEpoch}.mp4',
        );
        final duration = _asDouble(task['duration']);
        return MediaResult(
          status: 'succeeded',
          kind: MediaKind.video,
          providerName: providerName,
          providerType: options.type,
          model: options.model,
          jobId: taskId,
          outputs: <MediaOutput>[
            MediaOutput(
              path: file.path,
              mime: 'video/mp4',
              kind: MediaKind.video,
              durationMs: duration == null ? null : (duration * 1000).round(),
            ),
          ],
        );
      }
      if (status == 'failed' || status == 'cancelled') {
        final error = task['error'];
        final message = error is Map ? error['message']?.toString() : null;
        throw MediaProviderException(
          message?.isNotEmpty == true ? message! : 'MiniMax video $status',
          hint: 'job $taskId',
        );
      }
    }

    return MediaResult(
      status: 'running',
      kind: MediaKind.video,
      providerName: providerName,
      providerType: options.type,
      model: options.model,
      jobId: taskId,
      stage: stage,
    );
  }
}

double? _asDouble(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}
