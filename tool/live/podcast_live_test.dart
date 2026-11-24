// Live podcast-lane check against the real gateway. Not part of `flutter test`
// (it scans test/, not tool/), because it spends GPU time and needs a real key.
// Run it explicitly:
//
//   HERMES_CUSTOM_INFERENCE_ZHIHENG_APP_API_KEY=... \
//   flutter test tool/live/podcast_live_test.dart --reporter expanded
//
// The key is read from the environment so no credential lives in the tree.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:Kelivo/core/services/podcast/podcast_models.dart';
import 'package:Kelivo/core/services/podcast/podcast_tool_executor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

const String _baseUrl = 'https://inference.zhiheng.app/v1';
const String _keyVar = 'HERMES_CUSTOM_INFERENCE_ZHIHENG_APP_API_KEY';
const String _chatModel = 'qwen3.8-27b-awq';

void main() {
  final apiKey = Platform.environment[_keyVar] ?? '';
  if (apiKey.isEmpty) {
    print('SKIP: $_keyVar is not set');
    return;
  }

  test('a topic becomes one playable wav episode on the live lane', () async {
    final client = http.Client();
    addTearDown(client.close);

    Future<String> runScript(String prompt) async {
      final response = await client
          .post(
            Uri.parse('$_baseUrl/chat/completions'),
            headers: <String, String>{
              'Authorization': 'Bearer $apiKey',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(<String, dynamic>{
              'model': _chatModel,
              'messages': <Map<String, String>>[
                <String, String>{'role': 'user', 'content': prompt},
              ],
              'temperature': 0.8,
              'max_tokens': 12000,
            }),
          )
          .timeout(const Duration(minutes: 4));
      if (response.statusCode != 200) {
        throw StateError(
          'script request failed (${response.statusCode}): '
          '${response.body.substring(0, response.body.length.clamp(0, 300))}',
        );
      }
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final choice =
          (decoded['choices'] as List<dynamic>).first as Map<String, dynamic>;
      final message = choice['message'] as Map<String, dynamic>;
      final content = message['content']?.toString() ?? '';
      if (content.trim().isEmpty) {
        throw StateError(
          'empty script content '
          '(finish=${choice['finish_reason']}, '
          'reasoning=${message['reasoning']?.toString().length ?? 0} chars)',
        );
      }
      print(
        'script finish=${choice['finish_reason']} '
        'chars=${message['content'].toString().length}',
      );
      return content;
    }

    final provider = PodcastProviderOptions(
      id: 'live',
      name: 'A100 OmniVoice',
      baseUrl: _baseUrl,
      apiKey: apiKey,
      model: 'tts-1',
      voiceA: 'alloy',
      voiceB: 'onyx',
    );

    final outputRoot = Directory('build/podcast-live');
    if (outputRoot.existsSync()) {
      await outputRoot.delete(recursive: true);
    }
    await outputRoot.create(recursive: true);

    final started = DateTime.now();
    final result =
        await PodcastToolExecutor(
          providers: <PodcastProviderOptions>[provider],
          runScript: runScript,
          client: client,
          outputRoot: () async => outputRoot,
          maxWait: const Duration(minutes: 12),
        ).run(
          arguments: <String, dynamic>{
            'topic':
                'Vì sao một trợ lý AI nên có bộ nhớ dài hạn, và cái giá phải trả',
            'minutes': 3,
            'language': 'Vietnamese',
            'host_a': 'Minh',
            'host_b': 'Lan',
          },
          conversationId: 'live',
        );
    final elapsed = DateTime.now().difference(started);

    print('elapsed=${elapsed.inSeconds}s');
    print(jsonEncode(result.toJson()));

    expect(result.status, 'succeeded', reason: result.error);
    expect(result.durationMs, isNotNull);
    expect(
      result.durationMs! > 60000,
      isTrue,
      reason: 'a three-minute episode came out at ${result.durationMs}ms',
    );
    expect(result.turnCount > 1, isTrue);
    expect(result.chapters.length, greaterThan(1));

    final file = File(result.path);
    expect(file.existsSync(), isTrue, reason: 'no file at ${result.path}');
    final header = await file.openRead(0, 12).expand((b) => b).toList();
    expect(
      String.fromCharCodes(header.sublist(0, 4)),
      'RIFF',
      reason: 'the written file is not a WAV',
    );
    expect(String.fromCharCodes(header.sublist(8, 12)), 'WAVE');
    print('file=${result.path} bytes=${await file.length()}');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
