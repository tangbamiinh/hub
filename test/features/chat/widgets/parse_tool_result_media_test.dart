import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/features/chat/widgets/timeline_visibility.dart';

void main() {
  group('parseToolResultMedia', () {
    test('decodes a succeeded image result and hides the raw JSON', () {
      final content = jsonEncode({
        'status': 'succeeded',
        'kind': 'image',
        'provider': 'Aliyun',
        'provider_type': 'aliyun',
        'model': 'wan2.5',
        'outputs': [
          {
            'path': '/data/user/0/app/files/media/image/c1/out.png',
            'mime': 'image/png',
            'kind': 'image',
            'width': 1024,
            'height': 1024,
          },
        ],
      });

      final (text, media) = parseToolResultMedia(
        content,
        toolName: 'generate_image',
      );

      expect(text, isEmpty);
      expect(media, isNotNull);
      expect(media!.status, 'succeeded');
      expect(media.kind, MediaKind.image);
      expect(media.providerName, 'Aliyun');
      expect(media.outputs.single.width, 1024);
    });

    test('keeps a failure result so the card can show the reason', () {
      final content = jsonEncode({
        'status': 'failed',
        'kind': 'video',
        'provider_type': 'vllmomni',
        'error': 'CUDA out of memory',
        'outputs': <dynamic>[],
      });

      final (_, media) = parseToolResultMedia(
        content,
        toolName: 'generate_video',
      );

      expect(media, isNotNull);
      expect(media!.succeeded, isFalse);
      expect(media.error, 'CUDA out of memory');
    });

    test('a running job keeps its job id for an honest card', () {
      final content = jsonEncode({
        'status': 'running',
        'kind': 'video',
        'job_id': 'job-9',
        'stage': '120s elapsed',
        'outputs': <dynamic>[],
      });

      final (_, media) = parseToolResultMedia(
        content,
        toolName: 'generate_video',
      );

      expect(media!.running, isTrue);
      expect(media.jobId, 'job-9');
      expect(media.stage, contains('120s'));
    });

    test('outputs without a path are dropped', () {
      final content = jsonEncode({
        'status': 'succeeded',
        'kind': 'music',
        'outputs': [
          {'path': '', 'mime': 'audio/mpeg', 'kind': 'music'},
          {'path': '/tmp/a.mp3', 'mime': 'audio/mpeg', 'kind': 'music'},
        ],
      });

      final (_, media) = parseToolResultMedia(
        content,
        toolName: 'generate_music',
      );

      expect(media!.outputs, hasLength(1));
      expect(media.outputs.single.path, '/tmp/a.mp3');
    });

    test('a success with no files falls back to the raw text', () {
      final content = jsonEncode({
        'status': 'succeeded',
        'kind': 'image',
        'outputs': <dynamic>[],
      });

      final (text, media) = parseToolResultMedia(
        content,
        toolName: 'generate_image',
      );

      expect(media, isNull);
      expect(text, content);
    });

    test('non-media tools and plain markdown are untouched', () {
      const markdown = '![cat](file:///tmp/cat.png)';
      expect(
        parseToolResultMedia(markdown, toolName: 'get_time_info').$2,
        isNull,
      );
      expect(
        parseToolResultMedia(markdown, toolName: 'generate_image').$2,
        isNull,
      );
      expect(
        parseToolResultMedia(null, toolName: 'generate_image').$1,
        isEmpty,
      );
    });

    test('json that is not a media object stays as text', () {
      const content = '{"temperature": 21, "city": "Hanoi"}';
      final (text, media) = parseToolResultMedia(
        content,
        toolName: 'generate_image',
      );
      expect(media, isNull);
      expect(text, content);
    });
  });
}
