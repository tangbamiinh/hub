import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../providers/settings_provider.dart';
import '../../api/chat_api_helpers.dart';
import '../media_adapter.dart';
import '../media_polling.dart';
import '../media_request.dart';

/// vLLM-Omni video adapter (`POST /videos`, `GET /videos/{id}`,
/// `GET /videos/{id}/content`).
///
/// This is the protocol self-hosted Wan / MiniMax-H3 servers speak, and the one
/// the fork's own GPU lane serves. A FastH3 lane is a four-step student and
/// refuses every other step count, while a base lane may want fifty, so the
/// front door is asked which lane is live (`/v1/lanes`) instead of hardcoding a
/// step count that would silently degrade one of them. Plain vLLM-Omni servers
/// have no such route and keep their own default.
class VllmOmniVideoAdapter implements MediaAdapter {
  const VllmOmniVideoAdapter();

  static const int defaultFps = 24;

  /// The lane probe must never delay a generation: a server without `/lanes`
  /// simply answers nothing useful, and the 3 s ceiling bounds the cost.
  static const Duration laneProbeTimeout = Duration(seconds: 3);

  @override
  MediaCapabilities capabilities(ProviderConfig provider, String modelId) =>
      const MediaCapabilities(
        aspectRatios: ['16:9', '9:16', '1:1'],
        durations: [3, 5, 10],
        resolutions: ['480p', '720p', '1080p'],
        supportsSeed: true,
      );

  @override
  Stream<MediaEvent> generate(
    MediaContext context,
    MediaRequest request,
  ) async* {
    final headers = context.headers(request.modelId, json: false);
    final model = apiModelId(context.provider, request.modelId);
    final canvas = _canvas(request);
    final steps = await _laneSteps(context, headers);
    final payload = context.body(
      request,
      {
        'model': model,
        'prompt': request.prompt,
        'fps': '$defaultFps',
        'extra_params': jsonEncode({
          'task': 't2va',
          'aspect_ratio': request.aspectRatio == 'auto'
              ? '16:9'
              : request.aspectRatio,
          if (request.durationSec case final seconds?) 'duration': seconds,
        }),
        if (canvas case (final width, final height)) ...{
          'width': '$width',
          'height': '$height',
        },
        if (request.parameters['seed'] case final int seed) 'seed': '$seed',
        if (steps > 0) 'num_inference_steps': '$steps',
      },
      includeExtra: false,
    );
    final submitted = http.MultipartRequest('POST', context.endpoint('videos'))
      ..headers.addAll(headers)
      ..headers.removeWhere((name, _) => name.toLowerCase() == 'content-type')
      ..fields.addAll(
        payload.map(
          (key, value) => MapEntry(key, value is String ? value : '$value'),
        ),
      );
    final created = await readMediaJson(
      await context.send(submitted, diagnosticBody: payload),
    );
    final id = Uri.encodeComponent(requireMediaTaskId(created['id']));
    final task = context.endpoint('videos/$id');
    final content = context.endpoint('videos/$id/content');
    yield* pollMediaTask(
      context,
      initial: created,
      poll: () => context.jsonRequest('GET', task, headers: headers),
      progress: (data) => mediaPercent(data['progress']),
      result: (data) {
        final status = data['status']?.toString().toLowerCase() ?? 'queued';
        if (const {
          'failed',
          'cancelled',
          'canceled',
          'expired',
        }.contains(status)) {
          failedMediaTask(data['error'] ?? data['message']);
        }
        if (status != 'completed' &&
            status != 'succeeded' &&
            status != 'success') {
          return null;
        }
        // The rendered file sits behind the provider's own auth, so it is
        // handed to the downloader as an authenticated URL rather than being
        // pulled into memory here.
        return [
          MediaResult(
            mime: (data['media_type'] ?? 'video/mp4').toString(),
            url: content,
            downloadHeaders: headers,
            width: canvas?.$1,
            height: canvas?.$2,
            durationMs: videoDurationMs(data['duration'] ?? request.durationSec),
          ),
        ];
      },
    );
  }

  /// Steps the loaded lane advertises, or 0 when the server has no `/lanes`.
  ///
  /// Probed per request on purpose: the adapter is a `const` singleton, so it
  /// cannot cache the answer across generations, and a lane can be swapped
  /// between them.
  Future<int> _laneSteps(
    MediaContext context,
    Map<String, String> headers,
  ) async {
    try {
      final response = await context.client
          .get(context.endpoint('lanes'), headers: headers)
          .timeout(laneProbeTimeout);
      if (response.statusCode != 200) return 0;
      final decoded = jsonDecode(response.body);
      final video = decoded is Map ? decoded['video'] : null;
      final raw = video is Map ? video['num_inference_steps'] : null;
      return raw is num && raw > 0 ? raw.toInt() : 0;
    } on Exception {
      // No lane endpoint (plain vLLM-Omni): the server default applies.
      return 0;
    }
  }

  /// `(width, height)` for the requested resolution short side and ratio.
  static (int, int)? _canvas(MediaRequest request) {
    final shortSide = int.tryParse(
      (request.resolution ?? '720p').replaceFirst(RegExp(r'[pP]$'), ''),
    );
    final parts = (request.aspectRatio == 'auto'
            ? '16:9'
            : request.aspectRatio)
        .split(':');
    final x = int.tryParse(parts.first);
    final y = parts.length == 2 ? int.tryParse(parts.last) : null;
    if (shortSide == null ||
        shortSide <= 0 ||
        x == null ||
        x <= 0 ||
        y == null ||
        y <= 0) {
      return null;
    }
    return x >= y
        ? ((shortSide * x / y).round(), shortSide)
        : (shortSide, (shortSide * y / x).round());
  }
}
