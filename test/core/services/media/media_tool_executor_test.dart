import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/core/services/media/media_tool_executor.dart';

const _pngB64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

MediaProviderOptions _imageProvider({bool enabled = true, String? type}) =>
    MediaProviderOptions(
      id: 'img',
      name: 'Local images',
      kind: MediaKind.image,
      type: type ?? 'openai',
      baseUrl: 'https://images.example.com/v1',
      apiKey: 'secret-key-value',
      model: 'sdxl',
      enabled: enabled,
    );

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('media_exec_test'));
  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  MediaToolExecutor build({
    List<MediaProviderOptions>? providers,
    MockClient? client,
  }) => MediaToolExecutor(
    providers: providers ?? [_imageProvider()],
    client:
        client ??
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'data': [
                {'b64_json': _pngB64},
              ],
            }),
            200,
          ),
        ),
    outputRoot: () async => root,
    maxWait: const {MediaKind.image: Duration(seconds: 5)},
  );

  test(
    'writes into generations/<kind>/<conversation> and returns JSON',
    () async {
      final result = await build().run(
        toolName: 'generate_image',
        arguments: {'prompt': 'a lighthouse at dusk'},
        conversationId: 'conv-42',
      );

      expect(result.status, 'succeeded');
      expect(result.kind, MediaKind.image);
      final path = result.outputs.single.path;
      expect(path, startsWith('${root.path}/generations/image/conv-42/'));

      final decoded = jsonDecode(result.toJsonString()) as Map<String, dynamic>;
      expect(decoded['status'], 'succeeded');
      expect(decoded['kind'], 'image');
      expect(decoded['provider'], 'Local images');
      expect((decoded['outputs'] as List), hasLength(1));
      expect(decoded['outputs'][0]['path'], path);
      expect(result.toJsonString(), isNot(contains('secret-key-value')));
    },
  );

  test('no configured provider is a failure the model can read', () async {
    final result = await build(providers: const []).run(
      toolName: 'generate_image',
      arguments: {'prompt': 'x'},
      conversationId: 'c',
    );

    expect(result.status, 'failed');
    expect(result.error, contains('no enabled image provider'));
    expect(result.outputs, isEmpty);
  });

  test('a disabled provider is not used', () async {
    final result = await build(providers: [_imageProvider(enabled: false)]).run(
      toolName: 'generate_image',
      arguments: {'prompt': 'x'},
      conversationId: 'c',
    );

    expect(result.status, 'failed');
    expect(result.error, contains('no enabled image provider'));
  });

  test('provider_id selects a specific configured provider', () async {
    final providers = [
      _imageProvider(),
      _imageProvider().copyWith(id: 'img2', name: 'Second'),
    ];
    final result = await build(providers: providers).run(
      toolName: 'generate_image',
      arguments: {'prompt': 'x', 'provider_id': 'img2'},
      conversationId: 'c',
    );

    expect(result.status, 'succeeded');
    expect(result.providerName, 'Second');
  });

  test('a mismatched adapter type is rejected before any request', () async {
    // kind says image, but the adapter named by type only speaks music.
    final mismatched = _imageProvider(type: 'yue2');
    var called = false;
    final client = MockClient((_) async {
      called = true;
      return http.Response('{}', 200);
    });

    final result = await build(providers: [mismatched], client: client).run(
      toolName: 'generate_image',
      arguments: {'prompt': 'x'},
      conversationId: 'c',
    );

    expect(called, isFalse);
    expect(result.status, 'failed');
    expect(result.error, contains('cannot generate image'));
  });

  test('provider errors are passed through with the key scrubbed', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'error': {'message': 'invalid key secret-key-value'},
        }),
        401,
      ),
    );

    final result = await build(client: client).run(
      toolName: 'generate_image',
      arguments: {'prompt': 'x'},
      conversationId: 'c',
    );

    expect(result.status, 'failed');
    expect(result.error, contains('invalid key'));
    expect(result.error, isNot(contains('secret-key-value')));
    expect(result.error, contains('***'));
  });

  test('missing prompt fails before touching the network', () async {
    var called = false;
    final client = MockClient((_) async {
      called = true;
      return http.Response('{}', 200);
    });

    final result = await build(
      client: client,
    ).run(toolName: 'generate_image', arguments: const {}, conversationId: 'c');

    expect(called, isFalse);
    expect(result.status, 'failed');
    expect(result.error, contains('missing required prompt'));
  });
}
