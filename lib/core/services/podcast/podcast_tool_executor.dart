import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'podcast_models.dart';
import 'podcast_script.dart';
import 'podcast_speech.dart';

/// Runs the one-shot chat completion that writes the episode script.
///
/// Injected so the executor never reaches into the chat stack itself: the app
/// wires it to `ChatApiService.generateText` with the assistant's own model,
/// and tests pass a canned answer.
typedef PodcastScriptRunner = Future<String> Function(String prompt);

/// Turns one `generate_podcast` tool call into a stitched audio file.
///
/// The pipeline is deliberately the same shape as the media lane — a local
/// tool, a JSON summary in the tool part, a file under the content directory —
/// but it is its own lane: a podcast is a script plus a dialogue, not a media
/// provider with an aspect ratio.
class PodcastToolExecutor {
  PodcastToolExecutor({
    required this.providers,
    required this.runScript,
    http.Client? client,
    this.outputRoot,
    this.maxWait = const Duration(minutes: 20),
  }) : client = client ?? sharedClient;

  /// One client for every executor: rebuilding per tool call leaked
  /// connections on Android.
  static final http.Client sharedClient = http.Client();

  /// Tool names owned by this lane.
  static const Set<String> toolNames = <String>{'generate_podcast'};

  /// Hard bounds the tool schema also advertises.
  static const int minMinutes = 2;
  static const int maxMinutes = 20;

  final List<PodcastProviderOptions> providers;
  final PodcastScriptRunner runScript;
  final http.Client client;

  /// Overrides the `<root>/generations/podcast/<conversation>` directory.
  /// Production passes `AppDirectories`; tests pass a temp dir.
  final Future<Directory> Function()? outputRoot;
  final Duration maxWait;

  /// Runs the tool. Never throws: every failure becomes `status: failed`.
  Future<PodcastResult> run({
    required Map<String, dynamic> arguments,
    required String conversationId,
  }) async {
    final provider = _selectProvider(arguments['provider_id']);
    if (provider == null) {
      return PodcastResult.failed(
        error:
            'no podcast voice provider is configured — add one in Settings → '
            'Media generation → Podcast',
      );
    }
    final topic = (arguments['topic'] ?? '').toString().trim();
    final sourceText = (arguments['source_text'] ?? '').toString().trim();
    if (topic.isEmpty && sourceText.isEmpty) {
      return PodcastResult.failed(
        providerName: provider.name,
        error: 'give the podcast a topic or some source text to work from',
      );
    }
    final minutes = _intArg(
      arguments['minutes'],
      fallback: 6,
      min: minMinutes,
      max: maxMinutes,
    );
    final language = (arguments['language'] ?? 'English').toString().trim();
    final style = (arguments['style'] ?? '').toString().trim();
    final hosts = <PodcastHost>[
      PodcastHost(
        index: 0,
        name: _hostName(arguments['host_a'], fallback: 'Alex'),
      ),
      PodcastHost(
        index: 1,
        name: _hostName(arguments['host_b'], fallback: 'Sam'),
      ),
    ];
    final deadline = DateTime.now().add(maxWait);

    final PodcastScript script;
    try {
      final prompt = buildPodcastScriptPrompt(
        topic: topic.isEmpty ? 'this material' : topic,
        hosts: hosts,
        minutes: minutes,
        language: language.isEmpty ? 'English' : language,
        style: style,
        sourceText: sourceText,
      );
      // Two drawings, not one: a reasoning model spends part of `max_tokens`
      // thinking and can answer with an empty content block, which is a
      // transport miss rather than a bad script. A second miss fails the call.
      Object? lastError;
      PodcastScript? parsed;
      for (var attempt = 1; attempt <= 2 && parsed == null; attempt++) {
        try {
          final raw = await runScript(prompt).timeout(
            const Duration(minutes: 5),
            onTimeout: () => throw PodcastScriptException(
              'the script model did not answer within five minutes',
            ),
          );
          if (raw.trim().isEmpty) {
            throw PodcastScriptException(
              'the script model returned an empty answer '
              '(reasoning models burn the token budget before the JSON)',
              raw: raw,
            );
          }
          parsed = parsePodcastScript(raw, hosts: hosts, fallbackTitle: topic);
        } on PodcastScriptException catch (error) {
          lastError = error;
        }
      }
      if (parsed == null) {
        throw lastError as PodcastScriptException;
      }
      script = parsed;
    } on PodcastScriptException catch (error) {
      return PodcastResult.failed(
        providerName: provider.name,
        error: error.message,
      );
    } on Exception catch (error) {
      return PodcastResult.failed(
        providerName: provider.name,
        error: 'script generation failed: $error',
      );
    }

    final speech = PodcastSpeechClient(provider, client: client);
    final batches = batchTurns(script.turns);
    final clips = <PcmClip>[];
    for (var i = 0; i < batches.length; i++) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        return PodcastResult.failed(
          providerName: provider.name,
          error:
              'the episode did not finish inside ${maxWait.inMinutes} minutes '
              '($i/$batches.length turns synthesised)',
        );
      }
      final batch = batches[i];
      try {
        clips.add(
          await speech.speak(
            batch.text,
            voice: provider.voiceFor(batch.speaker),
            timeout: remaining < PodcastSpeechClient.defaultTimeout
                ? remaining
                : PodcastSpeechClient.defaultTimeout,
          ),
        );
      } on PodcastSpeechException catch (error) {
        return PodcastResult.failed(
          providerName: provider.name,
          error: 'turn ${i + 1}/$batches.length failed: ${error.message}',
        );
      }
    }

    final StitchedAudio stitched;
    try {
      stitched = WavStitcher.stitch(clips, gapMs: provider.gapMs);
    } on PodcastSpeechException catch (error) {
      return PodcastResult.failed(
        providerName: provider.name,
        error: error.message,
      );
    }

    try {
      final root =
          await (outputRoot?.call() ??
              Future<Directory>.value(Directory.systemTemp));
      final dir = Directory(
        '${root.path}/generations/podcast/${_safeSegment(conversationId)}',
      );
      await dir.create(recursive: true);
      final stamp = DateTime.now()
          .toUtc()
          .toIso8601String()
          .replaceAll(RegExp(r'[^0-9]'), '')
          .substring(0, 14);
      final file = await stitched.writeTo('${dir.path}/podcast_$stamp.wav');
      final chapters = <PodcastChapter>[];
      for (var i = 0; i < batches.length; i++) {
        final offsetBytes = stitched.clipOffsets[i];
        final frames = offsetBytes ~/ (stitched.channels * 2);
        chapters.add(
          PodcastChapter(
            startMs: (frames * 1000 / stitched.sampleRate).round(),
            speaker: batches[i].speaker,
            text: batches[i].text,
          ),
        );
      }
      return PodcastResult(
        status: 'succeeded',
        title: script.title,
        providerName: provider.name,
        model: provider.model,
        path: file.path,
        mime: 'audio/wav',
        durationMs: stitched.duration.inMilliseconds,
        chapters: chapters,
        hosts: hosts,
        turnCount: script.turns.length,
        warning: stitched.assumedFormat
            ? 'the voice server answered headerless PCM; the '
                  '${provider.sampleRate} Hz rate from the provider settings was '
                  'assumed — if the audio plays too fast or too slow, fix the '
                  'rate there'
            : '',
      );
    } on FileSystemException catch (error) {
      return PodcastResult.failed(
        providerName: provider.name,
        error: 'could not write the episode: ${error.message}',
      );
    }
  }

  PodcastProviderOptions? _selectProvider(Object? requestedId) {
    final id = requestedId?.toString().trim() ?? '';
    if (id.isNotEmpty) {
      for (final provider in providers) {
        if (provider.id == id && provider.isConfigured) return provider;
      }
    }
    for (final provider in providers) {
      if (provider.enabled && provider.isConfigured) return provider;
    }
    return null;
  }

  static int _intArg(
    Object? value, {
    required int fallback,
    required int min,
    required int max,
  }) {
    final parsed = switch (value) {
      int() => value,
      num() => value.round(),
      String() => int.tryParse(value.trim()),
      _ => null,
    };
    if (parsed == null) return fallback;
    return parsed.clamp(min, max);
  }

  static String _hostName(Object? value, {required String fallback}) {
    final name = value?.toString().trim() ?? '';
    if (name.isEmpty) return fallback;
    return name.length > 24 ? name.substring(0, 24) : name;
  }

  static String _safeSegment(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return cleaned.isEmpty ? 'unsaved' : cleaned;
  }
}
