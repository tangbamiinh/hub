import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/core/services/media/media_provider.dart';
import 'package:Kelivo/core/services/media/vllmomni_video_provider.dart';

MediaProviderOptions _options() => const MediaProviderOptions(
  id: 'vid1',
  name: 'Omni',
  kind: MediaKind.video,
  type: 'vllmomni',
  baseUrl: 'https://omni.example.com/v1',
  apiKey: 'omni-key',
  model: 'MiniMax-H3',
  aspectRatio: '16:9',
  resolution: '720P',
);

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('vllmomni_test'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test(
    'submits the documented multipart form, polls, then downloads',
    () async {
      final paths = <String>[];
      var polls = 0;
      final client = MockClient((request) async {
        // The adapter probes /lanes first; a plain server 404s it.
        if (request.url.path == '/v1/lanes') {
          return http.Response('not found', 404);
        }
        paths.add('${request.method} ${request.url.path}');
        if (request.method == 'POST' && request.url.path == '/v1/videos') {
          expect(request.headers['Authorization'], 'Bearer omni-key');
          final body = latin1.decode(request.bodyBytes);
          expect(body, contains('name="model"'));
          expect(body, contains('MiniMax-H3'));
          expect(body, contains('name="extra_params"'));
          expect(body, contains('"aspect_ratio":"16:9"'));
          expect(body, contains('name="width"'));
          expect(body, contains('1280'));
          expect(body, contains('name="height"'));
          // 720 is snapped down to a multiple of 32 (the DiT patch grid).
          expect(body, contains('704'));
          return http.Response(
            jsonEncode({'id': 'job-1', 'status': 'queued'}),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/v1/videos/job-1') {
          polls++;
          return http.Response(
            jsonEncode({
              'id': 'job-1',
              'status': polls < 2 ? 'in_progress' : 'completed',
              'progress': polls / 2,
              'media_type': 'video/mp4',
              'duration_s': 5,
            }),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/v1/videos/job-1/content') {
          expect(request.headers['Authorization'], 'Bearer omni-key');
          return http.Response.bytes([0, 1, 2, 3], 200);
        }
        return http.Response('not found', 404);
      });

      final result = await VllmOmniVideoProvider(_options(), client: client)
          .generate(
            MediaRequest(
              prompt: 'a paper boat on a puddle',
              aspectRatio: '16:9',
              resolution: '720P',
              durationSeconds: 5,
            ),
            outputDir: dir,
          );

      expect(result.status, 'succeeded');
      expect(result.jobId, 'job-1');
      expect(result.outputs.single.mime, 'video/mp4');
      expect(result.outputs.single.durationMs, 5000);
      expect(File(result.outputs.single.path).existsSync(), isTrue);
      expect(paths, [
        'POST /v1/videos',
        'GET /v1/videos/job-1',
        'GET /v1/videos/job-1',
        'GET /v1/videos/job-1/content',
      ]);
    },
  );

  test('a MiniMax-shaped 404 explains the protocol mismatch', () async {
    final client = MockClient(
      (_) async => http.Response(jsonEncode({'detail': 'Not Found'}), 404),
    );

    await expectLater(
      VllmOmniVideoProvider(_options(), client: client).generate(
        MediaRequest(prompt: 'anything', durationSeconds: 5),
        outputDir: dir,
      ),
      throwsA(
        isA<MediaProviderException>()
            .having((e) => e.statusCode, 'statusCode', 404)
            .having((e) => e.hint, 'hint', contains('protocol')),
      ),
    );
  });

  test('reports a failed job with the provider message', () async {
    var polls = 0;
    final client = MockClient((request) async {
      // The adapter probes /lanes first; a plain server 404s it.
      if (request.url.path == '/v1/lanes') {
        return http.Response('not found', 404);
      }
      if (request.method == 'POST') {
        return http.Response(
          jsonEncode({'id': 'job-2', 'status': 'queued'}),
          200,
        );
      }
      polls++;
      return http.Response(
        jsonEncode({
          'id': 'job-2',
          'status': 'failed',
          'error': {'code': 'oom', 'message': 'CUDA out of memory'},
        }),
        200,
      );
    });

    await expectLater(
      VllmOmniVideoProvider(_options(), client: client).generate(
        MediaRequest(prompt: 'anything', durationSeconds: 5),
        outputDir: dir,
      ),
      throwsA(
        isA<MediaProviderException>().having(
          (e) => e.message,
          'message',
          contains('CUDA out of memory'),
        ),
      ),
    );
    expect(polls, 1);
  });

  test(
    'a fast lane is asked for its step count, a plain server is not',
    () async {
      final bodies = <String>[];
      var lane = 'fast';
      final client = MockClient((request) async {
        if (request.url.path == '/v1/lanes') {
          if (lane == 'none') return http.Response('nope', 404);
          return http.Response(
            jsonEncode({
              'video': {'lane': 'fast', 'num_inference_steps': 4},
            }),
            200,
          );
        }
        if (request.method == 'POST') {
          bodies.add(latin1.decode(request.bodyBytes));
          return http.Response(jsonEncode({'id': 'job-x'}), 200);
        }
        return http.Response(
          jsonEncode({
            'id': 'job-x',
            'status': 'completed',
            'content': {'url': 'https://example.test/clip.mp4'},
          }),
          200,
        );
      });

      await VllmOmniVideoProvider(_options(), client: client).generate(
        MediaRequest(prompt: 'anything', durationSeconds: 4),
        outputDir: dir,
        maxWait: const Duration(minutes: 1),
      );
      expect(bodies.single, contains('name="num_inference_steps"'));
      expect(bodies.single, contains('\r\n4\r\n'));

      lane = 'none';
      bodies.clear();
      await VllmOmniVideoProvider(_options(), client: client).generate(
        MediaRequest(prompt: 'anything', durationSeconds: 4),
        outputDir: dir,
        maxWait: const Duration(minutes: 1),
      );
      expect(bodies.single, isNot(contains('num_inference_steps')));
    },
  );

  test('a transient network blip mid-poll does not lose the render', () async {
    var polls = 0;
    final client = MockClient((request) async {
      // The adapter probes /lanes first; a plain server 404s it.
      if (request.url.path == '/v1/lanes') {
        return http.Response('not found', 404);
      }
      if (request.method == 'POST') {
        return http.Response(jsonEncode({'id': 'job-blip'}), 200);
      }
      if (request.url.path.endsWith('/content')) {
        return http.Response.bytes([0, 1, 2, 3], 200);
      }
      polls++;
      // The first real device run died here: one DNS failure while polling
      // threw away a ten-minute render.
      if (polls <= 2) {
        throw http.ClientException('Failed host lookup: example.test');
      }
      return http.Response(
        jsonEncode({
          'id': 'job-blip',
          'status': 'completed',
          'content': {'url': 'https://example.test/clip.mp4'},
        }),
        200,
      );
    });

    final result = await VllmOmniVideoProvider(_options(), client: client)
        .generate(
          MediaRequest(prompt: 'anything', durationSeconds: 4),
          outputDir: dir,
          maxWait: const Duration(minutes: 1),
        );

    expect(polls, 3);
    expect(result.status, 'succeeded');
    expect(result.outputs.single.path, endsWith('.mp4'));
  });

  test(
    'a job still running at the deadline returns running plus its id',
    () async {
      final client = MockClient((request) async {
        // The adapter probes /lanes first; a plain server 404s it.
        if (request.url.path == '/v1/lanes') {
          return http.Response('not found', 404);
        }
        if (request.method == 'POST') {
          return http.Response(jsonEncode({'id': 'job-slow'}), 200);
        }
        return http.Response(
          jsonEncode({
            'id': 'job-slow',
            'status': 'in_progress',
            'progress': 12,
          }),
          200,
        );
      });

      final result = await VllmOmniVideoProvider(_options(), client: client)
          .generate(
            MediaRequest(prompt: 'anything', durationSeconds: 4),
            outputDir: dir,
            maxWait: const Duration(milliseconds: 50),
          );

      expect(result.status, 'running');
      expect(result.jobId, 'job-slow');
      expect(result.outputs, isEmpty);
      expect(result.error, isNull);
    },
  );
}
