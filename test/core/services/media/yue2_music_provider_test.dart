import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/core/services/media/media_provider.dart';
import 'package:Kelivo/core/services/media/yue2_music_provider.dart';

MediaProviderOptions _options() => const MediaProviderOptions(
  id: 'music1',
  name: 'Music',
  kind: MediaKind.music,
  type: 'yue2',
  baseUrl: 'https://music.example.com/v1',
  apiKey: 'music-key',
  model: 'yue2',
  durationSeconds: 60,
);

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('yue2_test'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('submits, polls twice, downloads mp3 and reports duration', () async {
    var polls = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.path == '/v1/music') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], 'yue2');
        expect(body['style'], 'lo-fi hip hop');
        expect(body['lyrics'], '[Instrumental]');
        expect(body['duration_seconds'], 60);
        expect(body['output_format'], 'mp3');
        return http.Response(
          jsonEncode({'id': 'song-1', 'status': 'queued'}),
          200,
        );
      }
      if (request.method == 'GET' && request.url.path == '/v1/music/song-1') {
        polls++;
        return http.Response(
          jsonEncode({
            'id': 'song-1',
            'status': polls < 2 ? 'running' : 'completed',
            'progress': polls * 40,
            'stage': 'diffusion',
            'audio': {'duration_seconds': 61.5},
            'truncated': false,
          }),
          200,
        );
      }
      if (request.method == 'GET' &&
          request.url.path == '/v1/music/song-1/content') {
        expect(request.url.queryParameters['format'], 'mp3');
        return http.Response.bytes([0x49, 0x44, 0x33, 0x04], 200);
      }
      return http.Response('not found', 404);
    });

    final result = await Yue2MusicProvider(_options(), client: client).generate(
      MediaRequest(prompt: '', style: 'lo-fi hip hop', durationSeconds: 60),
      outputDir: dir,
    );

    expect(result.status, 'succeeded');
    expect(result.outputs.single.mime, 'audio/mpeg');
    expect(result.outputs.single.durationMs, 61500);
    expect(result.stage, isNull);
    expect(File(result.outputs.single.path).existsSync(), isTrue);
  });

  test('truncated tracks are labelled instead of hidden', () async {
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        return http.Response(jsonEncode({'id': 'song-2'}), 200);
      }
      if (request.url.path.endsWith('/content')) {
        return http.Response.bytes([0x49, 0x44, 0x33], 200);
      }
      return http.Response(
        jsonEncode({
          'id': 'song-2',
          'status': 'completed',
          'progress': 100,
          'audio': {'duration_seconds': 30},
          'truncated': true,
        }),
        200,
      );
    });

    final result = await Yue2MusicProvider(_options(), client: client).generate(
      MediaRequest(prompt: '', style: 'ambient', durationSeconds: 60),
      outputDir: dir,
    );

    expect(result.status, 'succeeded');
    expect(result.stage, 'truncated');
  });

  test(
    'a full-length render is not flagged even when the server says so',
    () async {
      final client = MockClient((request) async {
        if (request.method == 'POST') {
          return http.Response(jsonEncode({'id': 'song-4'}), 200);
        }
        if (request.url.path.endsWith('/content')) {
          return http.Response.bytes([0x49, 0x44, 0x33], 200);
        }
        return http.Response(
          jsonEncode({
            'id': 'song-4',
            'status': 'completed',
            'progress': 100,
            'stage': 'truncated',
            'audio': {'duration_seconds': 20},
            'truncated': true,
          }),
          200,
        );
      });

      final result = await Yue2MusicProvider(_options(), client: client)
          .generate(
            MediaRequest(prompt: '', style: 'ambient', durationSeconds: 20),
            outputDir: dir,
          );

      expect(result.status, 'succeeded');
      expect(result.stage, isNull);
      expect(result.outputs.single.durationMs, 20000);
    },
  );

  test('failed jobs carry the server error', () async {
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        return http.Response(jsonEncode({'id': 'song-3'}), 200);
      }
      return http.Response(
        jsonEncode({
          'id': 'song-3',
          'status': 'failed',
          'error': 'model overloaded',
        }),
        200,
      );
    });

    await expectLater(
      Yue2MusicProvider(_options(), client: client).generate(
        MediaRequest(prompt: '', style: 'ambient'),
        outputDir: dir,
      ),
      throwsA(
        isA<MediaProviderException>().having(
          (e) => e.message,
          'message',
          contains('model overloaded'),
        ),
      ),
    );
  });
}
