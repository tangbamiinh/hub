import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'podcast_models.dart';

/// A decoded chunk of speech, always 16-bit PCM in memory.
class PcmClip {
  const PcmClip({
    required this.pcm,
    required this.sampleRate,
    required this.channels,
    this.assumedFormat = false,
  });

  /// Raw little-endian signed 16-bit samples, interleaved.
  final Uint8List pcm;
  final int sampleRate;
  final int channels;

  /// True when the server answered without a container header and the rate
  /// had to be assumed. Surfaced to the user, never hidden — a wrong rate
  /// plays at the wrong speed.
  final bool assumedFormat;

  static const int bitsPerSample = 16;

  int get bytesPerFrame => channels * (bitsPerSample ~/ 8);

  int get frames => bytesPerFrame == 0 ? 0 : pcm.length ~/ bytesPerFrame;

  Duration get duration => Duration(
    microseconds: sampleRate == 0
        ? 0
        : (frames * Duration.microsecondsPerSecond / sampleRate).round(),
  );
}

/// Failure while synthesising one turn. Safe to show the model.
class PodcastSpeechException implements Exception {
  PodcastSpeechException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Speaks one chunk of text through an OpenAI-compatible `/v1/audio/speech`.
///
/// WAV is requested explicitly: measured against the A100 gateway, asking for
/// `mp3` returns **headerless PCM** with `Content-Type: audio/pcm`, so a client
/// that trusts the requested format produces a corrupt file. The decoder sniffs
/// the body instead of trusting the header.
class PodcastSpeechClient {
  PodcastSpeechClient(this.options, {http.Client? client})
    : client = client ?? http.Client();

  final PodcastProviderOptions options;
  final http.Client client;

  /// Long inputs are spoken for a long time; the request itself is synchronous.
  static const Duration defaultTimeout = Duration(minutes: 3);

  Uri get endpoint {
    final base = options.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base/audio/speech');
  }

  Future<PcmClip> speak(
    String text, {
    required String voice,
    Duration timeout = defaultTimeout,
  }) async {
    final body = jsonEncode(<String, dynamic>{
      'model': options.model,
      'input': text,
      'voice': voice,
      'response_format': 'wav',
    });
    http.Response response;
    try {
      response = await client
          .post(
            endpoint,
            headers: <String, String>{
              'Authorization': 'Bearer ${options.apiKey}',
              'Content-Type': 'application/json',
            },
            body: body,
          )
          .timeout(timeout);
    } on Exception catch (error) {
      throw PodcastSpeechException('speech request failed: $error');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PodcastSpeechException(
        _describeFailure(response),
        statusCode: response.statusCode,
      );
    }
    final clip = decode(response.bodyBytes);
    if (clip.pcm.isEmpty) {
      throw PodcastSpeechException(
        'the server returned no audio for this turn',
      );
    }
    return clip;
  }

  /// Decodes a WAV body, or accepts headerless PCM when the server sent it.
  PcmClip decode(Uint8List bytes) {
    if (bytes.length < 4) {
      throw PodcastSpeechException('the server returned an empty audio body');
    }
    if (_isRiff(bytes)) return _decodeWav(bytes);
    if (_looksLikeMp3(bytes)) {
      throw PodcastSpeechException(
        'the server answered MP3; this lane stitches PCM and needs '
        '`response_format: wav`',
      );
    }
    // Headerless PCM: the measured behaviour of the self-hosted OmniVoice shim
    // for any requested format. The sample rate cannot be recovered from the
    // bytes, so the configured rate is used and the assumption is reported.
    return PcmClip(
      pcm: bytes,
      sampleRate: options.sampleRate,
      channels: 1,
      assumedFormat: true,
    );
  }

  static bool _isRiff(Uint8List b) =>
      b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x41 &&
      b[10] == 0x56 &&
      b[11] == 0x45;

  static bool _looksLikeMp3(Uint8List b) =>
      (b.length >= 3 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) ||
      (b.length >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0);

  PcmClip _decodeWav(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    var sampleRate = 0;
    var channels = 0;
    var bits = 0;
    var format = 1;
    Uint8List? pcm;
    var offset = 12;
    while (offset + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes, offset, offset + 4);
      final size = data.getUint32(offset + 4, Endian.little);
      final bodyStart = offset + 8;
      if (id == 'fmt ' && bodyStart + 16 <= bytes.length) {
        format = data.getUint16(bodyStart, Endian.little);
        channels = data.getUint16(bodyStart + 2, Endian.little);
        sampleRate = data.getUint32(bodyStart + 4, Endian.little);
        bits = data.getUint16(bodyStart + 14, Endian.little);
      } else if (id == 'data') {
        final end = math.min(bodyStart + size, bytes.length);
        pcm = Uint8List.sublistView(bytes, bodyStart, end);
      }
      // RIFF chunks are word aligned: an odd size carries one pad byte.
      offset = bodyStart + size + (size.isOdd ? 1 : 0);
    }
    if (pcm == null) {
      throw PodcastSpeechException('the WAV answer carried no data chunk');
    }
    if (format != 1) {
      throw PodcastSpeechException(
        'the WAV answer is not uncompressed PCM (format $format)',
      );
    }
    if (bits != PcmClip.bitsPerSample) {
      throw PodcastSpeechException(
        'the WAV answer is $bits-bit; this lane needs 16-bit PCM',
      );
    }
    if (sampleRate <= 0 || channels <= 0) {
      throw PodcastSpeechException('the WAV answer has no usable fmt chunk');
    }
    return PcmClip(pcm: pcm, sampleRate: sampleRate, channels: channels);
  }

  String _describeFailure(http.Response response) {
    String detail;
    try {
      final decoded = jsonDecode(response.body);
      detail = switch (decoded) {
        {'error': final Object error} when error is Map =>
          (error['message']?.toString() ?? error.toString()),
        {'error': final Object error} => error.toString(),
        _ => decoded is Map ? (decoded['detail']?.toString() ?? '') : '',
      };
    } catch (_) {
      detail = response.body.trim();
    }
    if (detail.length > 400) detail = '${detail.substring(0, 400)}…';
    return detail.isEmpty
        ? 'speech request failed with HTTP ${response.statusCode}'
        : 'speech request failed (HTTP ${response.statusCode}): $detail';
  }
}

/// Writes 16-bit PCM clips into one WAV file, inserting silence between turns.
class WavStitcher {
  const WavStitcher._();

  /// Concatenates [clips] and returns the encoded file plus per-clip offsets.
  ///
  /// Every clip must share the sample rate and channel count: there is no
  /// resampler on the device, and silently mixing rates would shift pitch.
  static StitchedAudio stitch(
    List<PcmClip> clips, {
    int gapMs = 260,
    int? fallbackSampleRate,
  }) {
    if (clips.isEmpty) {
      throw PodcastSpeechException(
        'nothing to stitch: no audio was synthesised',
      );
    }
    final sampleRate = clips.first.sampleRate;
    final channels = clips.first.channels;
    for (final clip in clips) {
      if (clip.sampleRate != sampleRate || clip.channels != channels) {
        throw PodcastSpeechException(
          'the voices disagreed on the audio format '
          '(${sampleRate}Hz/${channels}ch vs '
          '${clip.sampleRate}Hz/${clip.channels}ch) — both hosts must use '
          'voices from the same server',
        );
      }
    }
    final bytesPerFrame = channels * (PcmClip.bitsPerSample ~/ 8);
    final gapFrames = (sampleRate * gapMs / 1000).round();
    final gap = Uint8List(gapFrames * bytesPerFrame);

    var totalBytes = 0;
    for (var i = 0; i < clips.length; i++) {
      totalBytes += clips[i].pcm.length;
      if (i != clips.length - 1) totalBytes += gap.length;
    }

    final out = Uint8List(44 + totalBytes);
    _writeHeader(out, totalBytes, sampleRate, channels);
    final starts = <int>[];
    var cursor = 44;
    for (var i = 0; i < clips.length; i++) {
      starts.add(cursor - 44);
      out.setRange(cursor, cursor + clips[i].pcm.length, clips[i].pcm);
      cursor += clips[i].pcm.length;
      if (i != clips.length - 1) {
        out.setRange(cursor, cursor + gap.length, gap);
        cursor += gap.length;
      }
    }
    final assumed = clips.any((clip) => clip.assumedFormat);
    return StitchedAudio(
      bytes: out,
      sampleRate: sampleRate,
      channels: channels,
      duration: Duration(
        microseconds:
            (totalBytes ~/ bytesPerFrame) *
            Duration.microsecondsPerSecond ~/
            sampleRate,
      ),
      clipOffsets: starts,
      assumedFormat: assumed,
    );
  }

  static void _writeHeader(
    Uint8List out,
    int dataBytes,
    int sampleRate,
    int channels,
  ) {
    final header = ByteData.sublistView(out);
    final byteRate = sampleRate * channels * (PcmClip.bitsPerSample ~/ 8);
    final blockAlign = channels * (PcmClip.bitsPerSample ~/ 8);
    out.setRange(0, 4, 'RIFF'.codeUnits);
    header.setUint32(4, 36 + dataBytes, Endian.little);
    out.setRange(8, 12, 'WAVE'.codeUnits);
    out.setRange(12, 16, 'fmt '.codeUnits);
    header.setUint32(16, 16, Endian.little); // PCM fmt chunk size
    header.setUint16(20, 1, Endian.little); // uncompressed PCM
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, PcmClip.bitsPerSample, Endian.little);
    out.setRange(36, 40, 'data'.codeUnits);
    header.setUint32(40, dataBytes, Endian.little);
  }
}

class StitchedAudio {
  const StitchedAudio({
    required this.bytes,
    required this.sampleRate,
    required this.channels,
    required this.duration,
    required this.clipOffsets,
    required this.assumedFormat,
  });

  final Uint8List bytes;
  final int sampleRate;
  final int channels;
  final Duration duration;

  /// Byte offset of each clip inside the `data` chunk.
  final List<int> clipOffsets;

  /// True when at least one clip arrived headerless.
  final bool assumedFormat;

  Future<File> writeTo(String path) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }
}
