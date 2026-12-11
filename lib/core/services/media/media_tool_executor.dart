import 'dart:io';

import 'package:http/http.dart' as http;

import '../../models/media_provider.dart';
import 'aliyun_image_provider.dart';
import 'media_provider.dart';
import 'minimax_video_provider.dart';
import 'openai_image_provider.dart';
import 'vllmomni_video_provider.dart';
import 'yue2_music_provider.dart';

/// Turns one media tool call into files on disk and a JSON summary the model
/// can read.
///
/// Deliberately provider-agnostic: [providers] is whatever the user configured
/// in Settings → Media generation, and every adapter is constructed here.
class MediaToolExecutor {
  MediaToolExecutor({
    required this.providers,
    http.Client? client,
    this.outputRoot,
    Map<MediaKind, Duration>? maxWait,
  }) : client = client ?? sharedClient,
       _maxWait = maxWait ?? defaultMaxWait;

  /// One client for every executor: adapters only ever issue bounded requests,
  /// and rebuilding a client per tool call leaked connections on Android.
  static final http.Client sharedClient = http.Client();

  static const Map<MediaKind, Duration> defaultMaxWait = <MediaKind, Duration>{
    MediaKind.image: Duration(minutes: 4),
    // MiniMax-H3 on the A100 needs ~9 min for 4 s and scales with length.
    MediaKind.video: Duration(minutes: 20),
    MediaKind.music: Duration(minutes: 8),
  };

  /// Tool names owned by this lane.
  static const Set<String> toolNames = <String>{
    'generate_image',
    'generate_video',
    'generate_music',
  };

  static MediaKind? kindForTool(String toolName) => switch (toolName) {
    'generate_image' => MediaKind.image,
    'generate_video' => MediaKind.video,
    'generate_music' => MediaKind.music,
    _ => null,
  };

  final List<MediaProviderOptions> providers;
  final http.Client client;

  /// Overrides the `<root>/generations/<kind>/<conversation>` directory. Production
  /// passes [AppDirectories] here; tests pass a temp dir.
  final Future<Directory> Function()? outputRoot;
  final Map<MediaKind, Duration> _maxWait;

  /// Runs the tool. Never throws: every failure becomes `status: failed`.
  Future<MediaResult> run({
    required String toolName,
    required Map<String, dynamic> arguments,
    required String conversationId,
  }) async {
    final kind = kindForTool(toolName);
    if (kind == null) {
      return MediaResult.failed(
        kind: MediaKind.image,
        providerName: '',
        providerType: '',
        model: '',
        error: 'unknown media tool: $toolName',
      );
    }

    final provider = _selectProvider(kind, arguments['provider_id']);
    if (provider == null) {
      return MediaResult.failed(
        kind: kind,
        providerName: '',
        providerType: '',
        model: '',
        error:
            'no enabled ${kind.wireName} provider is configured — add one in '
            'Settings → Media generation',
      );
    }

    final request = _requestFor(kind, arguments, provider);
    if (request == null) {
      return MediaResult.failed(
        kind: kind,
        providerName: provider.name,
        providerType: provider.type,
        model: provider.model,
        error: 'missing required prompt for ${kind.wireName} generation',
      );
    }
    if (kind == MediaKind.music &&
        request.style.trim().isEmpty &&
        request.prompt.trim().isEmpty) {
      return MediaResult.failed(
        kind: kind,
        providerName: provider.name,
        providerType: provider.type,
        model: provider.model,
        error: 'missing style for music generation',
      );
    }

    final root = outputRoot != null
        ? await outputRoot!()
        : await _defaultOutputRoot();
    final dir = Directory(
      '${root.path}/generations/${kind.wireName}/$conversationId',
    );
    final adapter = _adapterFor(provider);
    if (adapter == null) {
      return MediaResult.failed(
        kind: kind,
        providerName: provider.name,
        providerType: provider.type,
        model: provider.model,
        error:
            'unknown provider type "${provider.type}" for ${kind.wireName} '
            '(supported: ${_supportedTypes(kind).join(', ')})',
      );
    }
    if (adapter.kind != kind) {
      return MediaResult.failed(
        kind: kind,
        providerName: provider.name,
        providerType: provider.type,
        model: provider.model,
        error:
            'provider type "${provider.type}" cannot generate '
            '${kind.wireName}',
      );
    }

    try {
      final result = await adapter.generate(
        request,
        outputDir: dir,
        maxWait: _maxWait[kind] ?? const Duration(minutes: 4),
      );
      return _sanitize(result, provider);
    } on MediaProviderException catch (e) {
      return _sanitize(
        MediaResult.failed(
          kind: kind,
          providerName: provider.name,
          providerType: provider.type,
          model: provider.model,
          error: e.message,
          stage: e.hint,
        ),
        provider,
      );
    } catch (e) {
      return _sanitize(
        MediaResult.failed(
          kind: kind,
          providerName: provider.name,
          providerType: provider.type,
          model: provider.model,
          error: e.toString(),
        ),
        provider,
      );
    }
  }

  /// First enabled, fully configured provider of [kind]; an explicit
  /// `provider_id` wins when it matches.
  MediaProviderOptions? _selectProvider(MediaKind kind, Object? requestedId) {
    final id = requestedId?.toString();
    if (id != null && id.isNotEmpty) {
      for (final provider in providers) {
        if (provider.id == id && provider.kind == kind && provider.enabled) {
          return provider;
        }
      }
    }
    for (final provider in providers) {
      if (provider.kind == kind && provider.enabled && provider.isConfigured) {
        return provider;
      }
    }
    return null;
  }

  MediaRequest? _requestFor(
    MediaKind kind,
    Map<String, dynamic> args,
    MediaProviderOptions provider,
  ) {
    final prompt = (args['prompt'] ?? args['text'] ?? '').toString().trim();
    if (kind != MediaKind.music && prompt.isEmpty) return null;
    final aspect = (args['aspect_ratio'] ?? provider.aspectRatio)
        .toString()
        .trim();
    final resolution = (args['resolution'] ?? provider.resolution)
        .toString()
        .trim();
    final duration =
        _asInt(args['duration_seconds']) ??
        (provider.durationSeconds > 0 ? provider.durationSeconds : null) ??
        switch (kind) {
          MediaKind.video => 5,
          MediaKind.music => 0,
          MediaKind.image => 0,
        };
    return MediaRequest(
      prompt: prompt,
      aspectRatio: aspect.isEmpty ? '1:1' : aspect,
      resolution: resolution,
      count: _asInt(args['count']) ?? 1,
      seed: _asInt(args['seed']),
      durationSeconds: duration,
      style: (args['style'] ?? '').toString(),
      lyrics: (args['lyrics'] ?? '').toString(),
      firstFramePath: args['first_frame_image']?.toString(),
    );
  }

  MediaProviderAdapter? _adapterFor(MediaProviderOptions provider) {
    return switch (provider.type) {
      'openai' => OpenAiImageProvider(provider, client: client),
      'aliyun' => AliyunImageProvider(provider, client: client),
      'vllmomni' => VllmOmniVideoProvider(provider, client: client),
      'minimax' => MiniMaxVideoProvider(provider, client: client),
      'yue2' => Yue2MusicProvider(provider, client: client),
      _ => null,
    };
  }

  static List<String> _supportedTypes(MediaKind kind) => switch (kind) {
    MediaKind.image => const <String>['openai', 'aliyun'],
    MediaKind.video => const <String>['vllmomni', 'minimax'],
    MediaKind.music => const <String>['yue2'],
  };

  /// Drops the API key from any string that could reach the transcript.
  MediaResult _sanitize(MediaResult result, MediaProviderOptions provider) {
    final key = provider.apiKey.trim();
    String clean(String? value) {
      if (value == null) return '';
      if (key.length < 8) return value;
      return value.replaceAll(key, '***');
    }

    return MediaResult(
      status: result.status,
      kind: result.kind,
      providerName: result.providerName,
      providerType: result.providerType,
      model: result.model,
      outputs: result.outputs,
      error: result.error == null ? null : clean(result.error),
      jobId: result.jobId,
      progress: result.progress,
      stage: result.stage == null ? null : clean(result.stage),
    );
  }

  /// Credential probe for Settings → Media generation.
  ///
  /// Deliberately cheap: one authenticated GET on a read-only path, never a
  /// generation. A 200 or a 404 both prove the key was accepted; 401/403 means
  /// the key is wrong, and a transport error means the URL is unreachable.
  static Future<String> probe(MediaProviderOptions provider) async {
    final base = provider.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty || provider.apiKey.trim().isEmpty) {
      return 'missing base URL or API key';
    }
    final path = switch (provider.type) {
      'openai' || 'aliyun' => '/models',
      'vllmomni' => '/videos',
      'minimax' => '/query/video_generation/probe',
      'yue2' => '/music/probe',
      _ => null,
    };
    if (path == null) return 'unknown provider type: ${provider.type}';
    try {
      final response = await sharedClient
          .get(
            Uri.parse('$base$path'),
            headers: <String, String>{
              'Authorization': 'Bearer ${provider.apiKey}',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 200 || response.statusCode == 404) {
        return 'HTTP ${response.statusCode} — credentials accepted';
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        return 'HTTP ${response.statusCode} — key rejected';
      }
      return 'HTTP ${response.statusCode} — ${_shortBody(response.body)}';
    } catch (error) {
      return 'unreachable: $error';
    }
  }

  static String _shortBody(String body) {
    final flat = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= 120 ? flat : '${flat.substring(0, 120)}…';
  }

  Future<Directory> _defaultOutputRoot() async {
    final custom = outputRoot;
    return custom == null ? Directory.systemTemp : custom();
  }
}

int? _asInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.round();
  return int.tryParse(value.toString());
}
