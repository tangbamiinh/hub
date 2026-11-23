import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/core/services/media/media_provider.dart';
import 'package:Kelivo/core/services/media/openai_image_provider.dart';

const _pngB64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

MediaProviderOptions _options({String model = 'some-local-model'}) =>
    MediaProviderOptions(
      id: 'img1',
      name: 'Images',
      kind: MediaKind.image,
      type: 'openai',
      baseUrl: 'https://api.example.com/v1/',
      apiKey: 'sk-test-key',
      model: model,
    );

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('openai_image_test'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('writes every b64 image and reads its pixel size', () async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['size'], '1024x1024');
      expect(body['n'], 2);
      expect(body['prompt'], 'a red fox');
      return http.Response(
        jsonEncode({
          'data': [
            {'b64_json': _pngB64},
            {'b64_json': _pngB64},
          ],
        }),
        200,
      );
    });

    final result = await OpenAiImageProvider(
      _options(),
      client: client,
    ).generate(MediaRequest(prompt: 'a red fox', count: 2), outputDir: dir);

    expect(result.status, 'succeeded');
    expect(result.outputs, hasLength(2));
    expect(result.outputs.first.width, 1);
    expect(result.outputs.first.height, 1);
    expect(result.outputs.first.mime, 'image/png');
    expect(File(result.outputs.first.path).existsSync(), isTrue);
    expect(
      requests.single.url.toString(),
      'https://api.example.com/v1/images/generations',
    );
    expect(requests.single.headers['Authorization'], 'Bearer sk-test-key');
  });

  test('clamps gpt-image canvases to the three supported sizes', () async {
    late Map<String, dynamic> sent;
    final client = MockClient((request) async {
      sent = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'data': [
            {'b64_json': _pngB64},
          ],
        }),
        200,
      );
    });

    await OpenAiImageProvider(
      _options(model: 'gpt-image-1'),
      client: client,
    ).generate(
      MediaRequest(prompt: 'wide shot', aspectRatio: '16:9'),
      outputDir: dir,
    );

    expect(sent['size'], '1536x1024');
  });

  test('keeps the computed canvas for self-hosted model names', () async {
    late Map<String, dynamic> sent;
    final client = MockClient((request) async {
      sent = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'data': [
            {'b64_json': _pngB64},
          ],
        }),
        200,
      );
    });

    await OpenAiImageProvider(
      _options(model: 'sdxl-turbo'),
      client: client,
    ).generate(
      MediaRequest(prompt: 'wide shot', aspectRatio: '16:9'),
      outputDir: dir,
    );

    // 1024 * 9/16 = 576, snapped down to a multiple of 32.
    expect(sent['size'], '1024x576');
  });

  test('surfaces the provider message on failure', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'error': {'message': 'quota exceeded for this key'},
        }),
        429,
      ),
    );

    await expectLater(
      OpenAiImageProvider(
        _options(),
        client: client,
      ).generate(MediaRequest(prompt: 'anything'), outputDir: dir),
      throwsA(
        isA<MediaProviderException>()
            .having((e) => e.message, 'message', contains('quota exceeded'))
            .having((e) => e.statusCode, 'statusCode', 429),
      ),
    );
  });

  test('treats a response without image payload as a failure', () async {
    final client = MockClient(
      (_) async => http.Response(jsonEncode({'data': <dynamic>[]}), 200),
    );

    await expectLater(
      OpenAiImageProvider(
        _options(),
        client: client,
      ).generate(MediaRequest(prompt: 'anything'), outputDir: dir),
      throwsA(isA<MediaProviderException>()),
    );
  });
}
