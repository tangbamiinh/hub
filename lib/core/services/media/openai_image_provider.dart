import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../models/media_provider.dart';
import 'media_provider.dart';

/// OpenAI-compatible `POST /images/generations` adapter.
///
/// Works for OpenAI itself, vLLM's image server and any gateway that speaks the
/// same shape. Handles both `b64_json` and `url` responses.
class OpenAiImageProvider extends MediaProviderAdapter {
  OpenAiImageProvider(super.options, {super.client});

  @override
  MediaKind get kind => MediaKind.image;

  @override
  Future<MediaResult> generate(
    MediaRequest request, {
    required Directory outputDir,
    Duration maxWait = const Duration(minutes: 4),
  }) async {
    final count = request.count.clamp(1, 4);
    final size = _sizeFor(request.canvas(), options.model);
    final body = <String, dynamic>{
      'model': options.model,
      'prompt': request.prompt,
      'n': count,
      'size': size,
      if (request.seed != null) 'seed': request.seed,
    };

    final http.Response response;
    try {
      response = await client
          .post(
            endpoint('/images/generations'),
            headers: jsonHeaders,
            body: jsonEncode(body),
          )
          .timeout(maxWait);
    } on TimeoutException {
      throw MediaProviderException(
        'image generation timed out after ${maxWait.inSeconds}s',
      );
    } on SocketException catch (e) {
      throw MediaProviderException(
        'cannot reach ${options.baseUrl}: ${e.message}',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw errorFor(response, 'image generation');
    }

    final decoded = jsonDecode(response.body);
    final entries = _imageEntries(decoded);
    if (entries.isEmpty) {
      throw MediaProviderException(
        'provider returned no image data (keys: '
        '${decoded is Map ? decoded.keys.take(6).join(', ') : decoded.runtimeType})',
      );
    }

    final pathParts = _pathParts(request.prompt);
    final outputs = <MediaOutput>[];
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final name = '${pathParts}_${stamp}_${i + 1}.png';
      File file;
      final b64 = entry.b64;
      if (b64 != null && b64.isNotEmpty) {
        await outputDir.create(recursive: true);
        file = File('${outputDir.path}/$name');
        await file.writeAsBytes(base64Decode(_stripDataUrl(b64)), flush: true);
      } else if (entry.url != null && entry.url!.isNotEmpty) {
        final mime = entry.mime ?? 'image/png';
        file = await download(
          entry.url!,
          outputDir,
          name.replaceAll(
            '.png',
            '.${MediaProviderAdapter.extensionFor(mime, MediaKind.image)}',
          ),
          bearer: _needsAuthForDownload(entry.url!) ? options.apiKey : null,
        );
      } else {
        continue;
      }
      final dimensions = _sizeOf(file);
      outputs.add(
        MediaOutput(
          path: file.path,
          mime: entry.mime ?? 'image/png',
          kind: MediaKind.image,
          width: dimensions?.$1,
          height: dimensions?.$2,
        ),
      );
    }

    if (outputs.isEmpty) {
      throw MediaProviderException('provider returned no usable image payload');
    }

    final revised = _revisedPrompt(decoded);
    return MediaResult(
      status: 'succeeded',
      kind: MediaKind.image,
      providerName: providerName,
      providerType: options.type,
      model: options.model,
      outputs: outputs,
      stage: revised,
    );
  }

  /// OpenAI proper only accepts three canvases for gpt-image/dall-e models;
  /// self-hosted servers accept the computed one.
  static String _sizeFor(String canvas, String model) {
    final lower = model.toLowerCase();
    if (!lower.contains('gpt-image') && !lower.contains('dall-e')) {
      return canvas;
    }
    const allowed = {'1024x1024', '1536x1024', '1024x1536'};
    if (allowed.contains(canvas)) return canvas;
    final parts = canvas.split('x');
    final w = int.tryParse(parts.first) ?? 1024;
    final h = int.tryParse(parts.last) ?? 1024;
    if (w == h) return '1024x1024';
    return w > h ? '1536x1024' : '1024x1536';
  }
}

class _ImageEntry {
  const _ImageEntry({this.b64, this.url, this.mime});

  final String? b64;
  final String? url;
  final String? mime;
}

List<_ImageEntry> _imageEntries(Object? decoded) {
  final entries = <_ImageEntry>[];
  if (decoded is! Map) return entries;
  final data = decoded['data'];
  if (data is List) {
    for (final item in data) {
      if (item is Map) {
        entries.add(
          _ImageEntry(
            b64: item['b64_json']?.toString(),
            url: item['url']?.toString(),
            mime: item['mime_type']?.toString(),
          ),
        );
      }
    }
    if (entries.isNotEmpty) return entries;
  }
  final images = decoded['images'];
  if (images is List) {
    for (final item in images) {
      if (item is String) {
        entries.add(_ImageEntry(b64: item));
      } else if (item is Map) {
        entries.add(
          _ImageEntry(
            b64: item['b64_json']?.toString() ?? item['image']?.toString(),
            url: item['url']?.toString(),
          ),
        );
      }
    }
  }
  return entries;
}

String? _revisedPrompt(Object? decoded) {
  if (decoded is! Map) return null;
  final value = decoded['revised_prompt'];
  return value is String && value.trim().isNotEmpty ? value.trim() : null;
}

/// Provider URLs on the same host need the bearer; signed CDN URLs must not
/// receive it (S3/GCS reject requests with both signature and Authorization).
bool _needsAuthForDownload(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  return host.contains('openai') || host.contains('aliyuncs');
}

String _stripDataUrl(String value) {
  final comma = value.indexOf(',');
  if (value.startsWith('data:') && comma != -1) {
    return value.substring(comma + 1);
  }
  return value;
}

String _pathParts(String prompt) {
  final slug = prompt
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final trimmed = slug.length > 40 ? slug.substring(0, 40) : slug;
  return trimmed.isEmpty ? 'image' : trimmed;
}

(int, int)? _sizeOf(File file) {
  try {
    final bytes = file.readAsBytesSync();
    return pngSize(bytes) ?? jpegSize(bytes) ?? webpSize(bytes);
  } catch (_) {
    return null;
  }
}

/// PNG width/height from the IHDR chunk.
(int, int)? pngSize(Uint8List bytes) {
  if (bytes.length < 24) return null;
  const signature = <int>[0x89, 0x50, 0x4E, 0x47];
  for (var i = 0; i < signature.length; i++) {
    if (bytes[i] != signature[i]) return null;
  }
  final data = ByteData.sublistView(bytes);
  return (data.getUint32(16), data.getUint32(20));
}

/// JPEG size from the first SOFn marker.
(int, int)? jpegSize(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
  var offset = 2;
  while (offset + 9 < bytes.length) {
    if (bytes[offset] != 0xFF) {
      offset++;
      continue;
    }
    final marker = bytes[offset + 1];
    final length = (bytes[offset + 2] << 8) | bytes[offset + 3];
    if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8) {
      final height = (bytes[offset + 5] << 8) | bytes[offset + 6];
      final width = (bytes[offset + 7] << 8) | bytes[offset + 8];
      return (width, height);
    }
    offset += 2 + length;
  }
  return null;
}

/// VP8/VP8L/VP8X dimensions.
(int, int)? webpSize(Uint8List bytes) {
  if (bytes.length < 30) return null;
  final riff = String.fromCharCodes(bytes.sublist(0, 4));
  final webp = String.fromCharCodes(bytes.sublist(8, 12));
  if (riff != 'RIFF' || webp != 'WEBP') return null;
  final chunk = String.fromCharCodes(bytes.sublist(12, 16));
  final data = ByteData.sublistView(bytes);
  if (chunk == 'VP8X') {
    final w =
        1 +
        (data.getUint8(24) |
            (data.getUint8(25) << 8) |
            (data.getUint8(26) << 16));
    final h =
        1 +
        (data.getUint8(27) |
            (data.getUint8(28) << 8) |
            (data.getUint8(29) << 16));
    return (w, h);
  }
  if (chunk == 'VP8 ') {
    final w = data.getUint16(26, Endian.little) & 0x3FFF;
    final h = data.getUint16(28, Endian.little) & 0x3FFF;
    return (w, h);
  }
  return null;
}
