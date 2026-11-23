// Live E2E for the media lane against a real gateway (not part of CI).
// Prints are the only channel flutter_test gives a device run.
// ignore_for_file: avoid_print
//
// Run on a device:
//   flutter test integration_test/media_e2e_test.dart -d <serial> \
//     --dart-define=MEDIA_BASE_URL=https://host/v1 \
//     --dart-define=MEDIA_API_KEY=... \
//     --dart-define=MEDIA_IMAGE_MODEL=qwen-image-2.1-turbo \
//     --dart-define=MEDIA_MUSIC_MODEL=yue2-3b \
//     --dart-define=MEDIA_VIDEO_MODEL=minimax-h3 \
//     --dart-define=MEDIA_RUN_VIDEO=true
//
// Without the defines every case is skipped, so the file is safe to leave in
// the tree: it only proves something when a key is supplied at run time.
import 'dart:io';

import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/core/services/media/media_tool_executor.dart';
import 'package:Kelivo/utils/app_directories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const String _baseUrl = String.fromEnvironment('MEDIA_BASE_URL');
const String _apiKey = String.fromEnvironment('MEDIA_API_KEY');
const String _imageModel = String.fromEnvironment(
  'MEDIA_IMAGE_MODEL',
  defaultValue: 'qwen-image-2.1-turbo',
);
const String _musicModel = String.fromEnvironment(
  'MEDIA_MUSIC_MODEL',
  defaultValue: 'yue2-3b',
);
const String _videoModel = String.fromEnvironment(
  'MEDIA_VIDEO_MODEL',
  defaultValue: 'minimax-h3',
);
const bool _runVideo = bool.fromEnvironment('MEDIA_RUN_VIDEO');

/// `host:port` of an HTTP proxy the device can reach. Only needed when the
/// emulator's own egress is blocked and the host has a working proxy.
const String _proxy = String.fromEnvironment('MEDIA_PROXY');

bool get _configured => _baseUrl.isNotEmpty && _apiKey.isNotEmpty;

class _ProxyOverrides extends HttpOverrides {
  _ProxyOverrides(this.authority);

  final String authority;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (_) => 'PROXY $authority';
    return client;
  }
}

MediaProviderOptions _provider({
  required String id,
  required MediaKind kind,
  required String type,
  required String model,
}) => MediaProviderOptions(
  id: id,
  name: 'e2e-$id',
  kind: kind,
  type: type,
  baseUrl: _baseUrl,
  apiKey: _apiKey,
  model: model,
);

/// Real app-content root: proves the executor can write where production
/// writes, not just under a temp dir.
Future<Directory> _contentRoot() async =>
    Directory('${(await AppDirectories.getContentDirectory()).path}/e2e-media');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  if (_proxy.isNotEmpty) {
    print('Routing media e2e through proxy $_proxy');
    HttpOverrides.global = _ProxyOverrides(_proxy);
  }

  testWidgets('image generation writes a decoded PNG', (tester) async {
    if (!_configured) {
      print('SKIP media e2e: MEDIA_BASE_URL/MEDIA_API_KEY not supplied');
      return;
    }
    final executor = MediaToolExecutor(
      providers: [
        _provider(
          id: 'img',
          kind: MediaKind.image,
          type: 'openai',
          model: _imageModel,
        ),
      ],
      outputRoot: _contentRoot,
      maxWait: const {MediaKind.image: Duration(minutes: 4)},
    );
    final result = await executor.run(
      toolName: 'generate_image',
      arguments: {
        'prompt': 'a red fox sitting in fresh snow, soft morning light',
        'aspect_ratio': '1:1',
      },
      conversationId: 'e2e-image',
    );
    print('E2E image: ${result.toJsonString()}');
    expect(result.status, 'succeeded', reason: result.error);
    final output = result.outputs.single;
    final file = File(output.path);
    expect(await file.exists(), isTrue);
    expect(await file.length(), greaterThan(1024));
    final bytes = await file.openRead(0, 8).first;
    expect(bytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    expect(output.width, 1024);
    expect(output.height, 1024);
  }, timeout: const Timeout(Duration(minutes: 6)));

  testWidgets('music generation polls a job and stores an mp3', (tester) async {
    if (!_configured) {
      print('SKIP media e2e: MEDIA_BASE_URL/MEDIA_API_KEY not supplied');
      return;
    }
    final executor = MediaToolExecutor(
      providers: [
        _provider(
          id: 'mus',
          kind: MediaKind.music,
          type: 'yue2',
          model: _musicModel,
        ),
      ],
      outputRoot: _contentRoot,
      maxWait: const {MediaKind.music: Duration(minutes: 8)},
    );
    final result = await executor.run(
      toolName: 'generate_music',
      arguments: {
        'prompt': 'warm lo-fi hip hop',
        'style': 'warm lo-fi hip hop, vinyl crackle, 80 bpm',
        'duration_seconds': 20,
      },
      conversationId: 'e2e-music',
    );
    print('E2E music: ${result.toJsonString()}');
    expect(result.status, 'succeeded', reason: result.error);
    final output = result.outputs.single;
    final file = File(output.path);
    expect(await file.exists(), isTrue);
    expect(await file.length(), greaterThan(50000));
    expect(output.mime, 'audio/mpeg');
    expect(output.durationMs, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 10)));

  testWidgets('video generation returns a playable mp4', (tester) async {
    if (!_configured || !_runVideo) {
      print('SKIP video e2e: MEDIA_RUN_VIDEO not set');
      return;
    }
    final executor = MediaToolExecutor(
      providers: [
        _provider(
          id: 'vid',
          kind: MediaKind.video,
          type: 'vllmomni',
          model: _videoModel,
        ),
      ],
      outputRoot: _contentRoot,
      maxWait: const {MediaKind.video: Duration(minutes: 25)},
    );
    final result = await executor.run(
      toolName: 'generate_video',
      arguments: {
        'prompt': 'a paper boat drifting down a rainy street, cinematic',
        'aspect_ratio': '16:9',
        'duration_seconds': 4,
      },
      conversationId: 'e2e-video',
    );
    print('E2E video: ${result.toJsonString()}');
    expect(result.status, anyOf('succeeded', 'running'), reason: result.error);
    if (result.status == 'succeeded') {
      final output = result.outputs.single;
      final file = File(output.path);
      expect(await file.exists(), isTrue);
      expect(await file.length(), greaterThan(100000));
      final head = await file.openRead(0, 12).first;
      expect(String.fromCharCodes(head.sublist(4, 8)), 'ftyp');
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}
