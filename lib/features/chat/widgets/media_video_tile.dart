import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:video_player/video_player.dart';

import '../../../core/models/media_provider.dart';
import '../../../icons/lucide_adapter.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_font_weights.dart';

/// Renders one generated video as a poster that turns into an inline player on
/// tap, so a chat never holds more than one decoder.
///
/// The poster is the cheap state: a reopened conversation only builds [Material]
/// chrome. The controller is created on the first tap and released as soon as
/// the tile is disposed or another tile starts playing.
class MediaVideoTile extends StatelessWidget {
  const MediaVideoTile({super.key, required this.output});

  final MediaOutput output;

  /// Test seam: the plugin cannot run under `flutter test`, so tests swap in a
  /// widget that stands in for the playing surface.
  @visibleForTesting
  static Widget Function(String path, VoidCallback onClose)? debugPlayerBuilder;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (!File(output.path).existsSync()) {
      return _MissingVideo(kind: output.kind);
    }
    final builder = debugPlayerBuilder;
    if (builder != null) return builder(output.path, () {});
    return _VideoPoster(output: output, l10n: l10n);
  }
}

/// Only one generated video plays at a time; starting another pauses the
/// previous one instead of stacking hardware decoders.
class _VideoPlayback {
  _VideoPlayback._();

  static final _VideoPlayback instance = _VideoPlayback._();

  Object? _owner;
  VoidCallback? _stop;

  void claim(Object owner, VoidCallback stop) {
    if (_owner != null && !identical(_owner, owner)) _stop?.call();
    _owner = owner;
    _stop = stop;
  }

  void release(Object owner) {
    if (identical(_owner, owner)) {
      _owner = null;
      _stop = null;
    }
  }
}

class _VideoPoster extends StatefulWidget {
  const _VideoPoster({required this.output, required this.l10n});

  final MediaOutput output;
  final AppLocalizations l10n;

  @override
  State<_VideoPoster> createState() => _VideoPosterState();
}

class _VideoPosterState extends State<_VideoPoster> {
  VideoPlayerController? _controller;
  bool _loading = false;
  bool _failed = false;

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  void _release() {
    final controller = _controller;
    if (controller == null) return;
    _controller = null;
    _VideoPlayback.instance.release(this);
    controller.removeListener(_onValue);
    controller.dispose();
  }

  void _stop() {
    final controller = _controller;
    if (controller == null) return;
    controller.pause();
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    if (_loading || _controller != null) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    final controller = VideoPlayerController.file(File(widget.output.path));
    try {
      await controller.initialize();
      await controller.setLooping(false);
      if (!mounted) {
        await controller.dispose();
        return;
      }
      _controller = controller;
      controller.addListener(_onValue);
      _VideoPlayback.instance.claim(this, _stop);
      await controller.play();
      if (mounted) setState(() => _loading = false);
    } catch (_) {
      await controller.dispose();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _onValue() {
    final controller = _controller;
    if (controller == null || !mounted) return;
    if (controller.value.isCompleted) {
      controller.pause();
      controller.seekTo(Duration.zero);
    }
    setState(() {});
  }

  Future<void> _toggle() async {
    final controller = _controller;
    if (controller == null) return _start();
    if (controller.value.isPlaying) {
      await controller.pause();
    } else {
      _VideoPlayback.instance.claim(this, _stop);
      await controller.play();
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = widget.l10n;
    final name = widget.output.path.split('/').last;
    final seconds = widget.output.durationMs == null
        ? null
        : (widget.output.durationMs! / 1000).round();
    final controller = _controller;

    if (controller != null && controller.value.isInitialized) {
      final playing = controller.value.isPlaying;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AspectRatio(
                  aspectRatio: controller.value.aspectRatio == 0
                      ? 16 / 9
                      : controller.value.aspectRatio,
                  child: VideoPlayer(controller),
                ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggle,
                  child: AnimatedOpacity(
                    opacity: playing ? 0 : 1,
                    duration: const Duration(milliseconds: 150),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        playing ? Lucide.Pause : Lucide.Play,
                        size: 22,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: VideoProgressIndicator(
                    controller,
                    allowScrubbing: true,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    colors: VideoProgressColors(
                      playedColor: cs.primary,
                      bufferedColor: Colors.white24,
                      backgroundColor: Colors.white10,
                    ),
                  ),
                ),
                Positioned(
                  right: 6,
                  top: 6,
                  child: _RoundIconButton(
                    icon: Lucide.Maximize,
                    onTap: () => OpenFilex.open(
                      widget.output.path,
                      type: widget.output.mime,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final subtitle = [
      _failed ? l10n.mediaToolFailedTitle : l10n.mediaToolOpenVideo,
      if (seconds != null) '${seconds}s',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _loading ? null : _start,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              children: [
                Icon(Lucide.FileVideo, size: 20, color: cs.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: AppFontWeights.medium,
                        ),
                      ),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _failed ? cs.error : cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_loading)
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: cs.primary,
                    ),
                  )
                else
                  Icon(Lucide.Play, size: 18, color: cs.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 14, color: Colors.white),
      ),
    );
  }
}

class _MissingVideo extends StatelessWidget {
  const _MissingVideo({required this.kind});

  final MediaKind kind;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(Lucide.FileVideo, size: 18, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${l10n.mediaToolFileMissing} (${kind.wireName})',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
