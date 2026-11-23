import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../models/media_provider.dart';
import 'media_provider.dart';
import 'openai_image_provider.dart' show pngSize, jpegSize, webpSize;

/// Aliyun Bailian (DashScope) image adapter.
///
/// Uses the synchronous multimodal-generation endpoint that wan2.5/qwen-image
/// serve, matching what the old RikkaHub fork called.
class AliyunImageProvider extends MediaProviderAdapter {
  AliyunImageProvider(super.options, {super.client});

  @override
  MediaKind get kind => MediaKind.image;

  @override
  Future<MediaResult> generate(
    MediaRequest request, {
    required Directory outputDir,
    Duration maxWait = const Duration(minutes: 4),
  }) async {
    final body = <String, dynamic>{
      'model': options.model,
      'input': <String, dynamic>{
        'messages': <dynamic>[
          <String, dynamic>{
            'role': 'user',
            'content': <dynamic>[
              <String, dynamic>{'text': request.prompt},
            ],
          },
        ],
      },
      'parameters': <String, dynamic>{
        'size': request.canvas(granularity: 8).replaceAll('x', '*'),
        'n': request.count.clamp(1, 4),
        if (request.seed != null) 'seed': request.seed,
      },
    };

    final http.Response response;
    try {
      response = await client
          .post(
            endpoint('/services/aigc/multimodal-generation/generation'),
            headers: jsonHeaders,
            body: jsonEncode(body),
          )
          .timeout(maxWait);
    } on TimeoutException {
      throw MediaProviderException(
        'Aliyun image generation timed out after ${maxWait.inSeconds}s',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw errorFor(response, 'Aliyun image generation');
    }

    final decoded = jsonDecode(response.body);
    final urls = <String>[];
    if (decoded is Map) {
      final output = decoded['output'];
      if (output is Map) {
        final choices = output['choices'];
        if (choices is List) {
          for (final choice in choices) {
            if (choice is! Map) continue;
            final message = choice['message'];
            if (message is! Map) continue;
            final content = message['content'];
            if (content is! List) continue;
            for (final item in content) {
              if (item is Map && item['image'] != null) {
                urls.add(item['image'].toString());
              }
            }
          }
        }
      }
    }
    if (urls.isEmpty) {
      final message = decoded is Map
          ? (decoded['message'] ?? decoded['code'] ?? 'no image returned')
          : 'no image returned';
      throw MediaProviderException('Aliyun returned no image: $message');
    }

    final outputs = <MediaOutput>[];
    for (var i = 0; i < urls.length; i++) {
      final url = urls[i];
      final mime = _mimeFor(url);
      final ext = MediaProviderAdapter.extensionFor(mime, MediaKind.image);
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final file = await download(
        url,
        outputDir,
        'aliyun_${stamp}_${i + 1}.$ext',
        bearer: url.contains('aliyuncs.com') && !url.contains('Signature=')
            ? options.apiKey
            : null,
      );
      final dimensions = _dimensionsOf(file);
      outputs.add(
        MediaOutput(
          path: file.path,
          mime: mime,
          kind: MediaKind.image,
          width: dimensions?.$1,
          height: dimensions?.$2,
        ),
      );
    }

    return MediaResult(
      status: 'succeeded',
      kind: MediaKind.image,
      providerName: providerName,
      providerType: options.type,
      model: options.model,
      outputs: outputs,
    );
  }

  static String _mimeFor(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('.jpg') || lower.contains('.jpeg')) return 'image/jpeg';
    if (lower.contains('.webp')) return 'image/webp';
    return 'image/png';
  }

  static (int, int)? _dimensionsOf(File file) {
    try {
      final bytes = file.readAsBytesSync();
      return pngSize(bytes) ?? jpegSize(bytes) ?? webpSize(bytes);
    } catch (_) {
      return null;
    }
  }
}
