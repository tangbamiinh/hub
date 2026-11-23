// Live video-lane check against a real gateway. Not part of `flutter test`
// (it scans test/, not tool/), because it spends ~40 s of GPU time and needs a
// real key. Run it explicitly:
//
//   HERMES_CUSTOM_INFERENCE_ZHIHENG_APP_API_KEY=... \
//   flutter test tool/live/media_live_video_test.dart --reporter expanded
//
// The key is read from the environment so no credential lives in the tree.
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/core/services/media/media_provider.dart';
import 'package:Kelivo/core/services/media/vllmomni_video_provider.dart';
import 'package:flutter_test/flutter_test.dart';

const String _baseUrl = 'https://inference.zhiheng.app/v1';
const String _keyVar = 'HERMES_CUSTOM_INFERENCE_ZHIHENG_APP_API_KEY';

void main() {
  final apiKey = Platform.environment[_keyVar] ?? '';
  if (apiKey.isEmpty) {
    print('SKIP: $_keyVar is not set');
    return;
  }

  test(
    'the installed provider shape renders a clip on the live lane',
    () async {
      final provider = VllmOmniVideoProvider(
        MediaProviderOptions(
          id: 'live',
          name: 'A100 video',
          kind: MediaKind.video,
          type: 'vllm_omni',
          baseUrl: _baseUrl,
          apiKey: apiKey,
          model: 'minimax-h3',
        ),
      );

      final outputDir = await Directory.systemTemp.createTemp('live-video-');
      addTearDown(() async {
        if (outputDir.existsSync()) await outputDir.delete(recursive: true);
      });

      final started = DateTime.now();
      final result = await provider.generate(
        const MediaRequest(
          prompt: 'a paper boat drifts down a rainy street, cinematic',
          aspectRatio: '16:9',
          durationSeconds: 4,
        ),
        outputDir: outputDir,
        maxWait: const Duration(minutes: 3),
      );
      final elapsed = DateTime.now().difference(started);

      print(
        'status=${result.status} job=${result.jobId} ${elapsed.inSeconds}s',
      );
      print('error=${result.error}');
      for (final output in result.outputs) {
        final size = output.path.isEmpty ? 0 : File(output.path).lengthSync();
        print(
          'output=${output.path} bytes=$size '
          '${output.width}x${output.height} ${output.durationMs}ms',
        );
      }

      expect(result.status, 'succeeded', reason: result.error ?? '');
      expect(result.outputs, isNotEmpty);
      expect(File(result.outputs.first.path).lengthSync(), greaterThan(100000));
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
