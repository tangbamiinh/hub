import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../models/media_provider.dart';
import 'media_provider.dart';

/// yue2-api music adapter: submit → poll → `GET /music/{id}/content?format=mp3`.
///
/// The job API is used instead of any synchronous route because a 3-minute song
/// takes ~75 s on an A100 and Cloudflare cuts proxied responses at 100 s.
class Yue2MusicProvider extends MediaProviderAdapter {
  Yue2MusicProvider(super.options, {super.client});

  @override
  MediaKind get kind => MediaKind.music;

  @override
  Future<MediaResult> generate(
    MediaRequest request, {
    required Directory outputDir,
    Duration maxWait = const Duration(minutes: 8),
  }) async {
    final style = request.style.trim().isEmpty
        ? request.prompt
        : request.style.trim();
    final lyrics = request.lyrics.trim().isEmpty
        ? '[Instrumental]'
        : request.lyrics;
    final body = <String, dynamic>{
      'model': options.model,
      'style': style,
      'lyrics': lyrics,
      if (request.durationSeconds > 0)
        'duration_seconds': request.durationSeconds,
      'output_format': 'mp3',
      if (request.seed != null) 'seed': request.seed,
    };

    final http.Response created;
    try {
      created = await client
          .post(
            endpoint('/music'),
            headers: jsonHeaders,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 90));
    } on TimeoutException {
      throw MediaProviderException('music submission timed out');
    }
    if (created.statusCode < 200 || created.statusCode >= 300) {
      throw errorFor(created, 'music submission');
    }
    final createdJson = jsonDecode(created.body);
    final jobId = createdJson is Map ? createdJson['id']?.toString() : null;
    if (jobId == null || jobId.isEmpty) {
      throw MediaProviderException('music provider returned no job id');
    }

    final deadline = DateTime.now().add(maxWait);
    var stage = 'queued';
    var progress = 0.0;
    var truncated = false;
    double? audioSeconds;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 2));
      final response = await poll(
        endpoint('/music/$jobId'),
        label: 'the music gateway',
        jobId: jobId,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw errorFor(response, 'music status');
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw MediaProviderException('music status returned a non-object body');
      }
      final status = decoded['status']?.toString().toLowerCase() ?? 'unknown';
      stage = decoded['stage']?.toString() ?? status;
      final rawProgress = decoded['progress'];
      if (rawProgress is num) progress = rawProgress.toDouble();
      truncated =
          decoded['truncated'] == true ||
          decoded['truncated']?.toString() == 'true';
      final audio = decoded['audio'];
      if (audio is Map) {
        final seconds = audio['duration_seconds'];
        if (seconds is num) audioSeconds = seconds.toDouble();
      }
      if (status == 'completed') {
        final requestedSeconds = request.durationSeconds.toDouble();
        final cutShort =
            truncated &&
            (audioSeconds == null ||
                requestedSeconds <= 0 ||
                audioSeconds < requestedSeconds - 1.0);
        final file = await download(
          endpoint(
            '/music/$jobId/content',
            query: {'format': 'mp3'},
          ).toString(),
          outputDir,
          'music_${DateTime.now().millisecondsSinceEpoch}.mp3',
          bearer: options.apiKey,
        );
        return MediaResult(
          status: 'succeeded',
          kind: MediaKind.music,
          providerName: providerName,
          providerType: options.type,
          model: options.model,
          jobId: jobId,
          progress: progress,
          // The server marks every yue2 render "truncated" because it slices
          // the model's output at the requested length, so only report the
          // flag when the audio really is shorter than asked for.
          stage: cutShort ? 'truncated' : null,
          outputs: <MediaOutput>[
            MediaOutput(
              path: file.path,
              mime: 'audio/mpeg',
              kind: MediaKind.music,
              durationMs: audioSeconds == null
                  ? null
                  : (audioSeconds * 1000).round(),
            ),
          ],
        );
      }
      if (status == 'failed' || status == 'cancelled') {
        final error = decoded['error'];
        throw MediaProviderException(
          error?.toString().isNotEmpty == true
              ? error.toString()
              : 'music job $status',
          hint: 'job $jobId',
        );
      }
    }

    return MediaResult(
      status: 'running',
      kind: MediaKind.music,
      providerName: providerName,
      providerType: options.type,
      model: options.model,
      jobId: jobId,
      progress: progress,
      stage: stage,
    );
  }
}
