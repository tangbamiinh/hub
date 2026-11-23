import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';

import '../../../core/models/media_provider.dart';
import '../../../icons/lucide_adapter.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/audio_clip_player.dart';
import '../../../theme/app_font_weights.dart';
import '../pages/image_viewer_page.dart';

/// Renders one media tool result inline in the timeline.
///
/// Everything is derived from the persisted tool string, so a chat that is
/// reopened hours later shows the same files (or the same failure) without
/// re-running anything.
class MediaToolContent extends StatelessWidget {
  const MediaToolContent({
    super.key,
    required this.result,
    this.hideImages = false,
  });

  final MediaResult result;

  /// Mirrors the "hide images in tool results" display preference.
  final bool hideImages;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (result.running) {
      return _StatusNote(
        icon: Lucide.Loader,
        color: cs.primary,
        title: l10n.mediaToolRunningTitle,
        body: [
          l10n.mediaToolRunningBody,
          if (result.stage != null && result.stage!.isNotEmpty) result.stage!,
          // The job id is what makes a timed-out render resume-able: it is the
          // same key the provider polls, so pasting it back is enough.
          if (result.jobId != null && result.jobId!.isNotEmpty)
            'job ${result.jobId}',
        ].join('\n'),
      );
    }

    if (result.status != 'succeeded') {
      return _StatusNote(
        icon: Lucide.CircleAlert,
        color: cs.error,
        title: l10n.mediaToolFailedTitle,
        body: [
          result.error?.trim().isNotEmpty == true
              ? result.error!.trim()
              : l10n.mediaToolFailedTitle,
          if (result.stage != null && result.stage!.isNotEmpty) result.stage!,
        ].join('\n'),
      );
    }

    final children = <Widget>[];
    for (final output in result.outputs) {
      switch (output.kind) {
        case MediaKind.image:
          children.add(_ImageOutput(output: output, hide: hideImages));
        case MediaKind.video:
          children.add(_FileTile(output: output, icon: Lucide.FileVideo));
        case MediaKind.music:
          children.add(_AudioTile(output: output));
      }
    }
    if (result.stage == 'truncated') {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            l10n.mediaToolTruncated,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

class _ImageOutput extends StatelessWidget {
  const _ImageOutput({required this.output, required this.hide});

  final MediaOutput output;
  final bool hide;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final file = File(output.path);
    if (!file.existsSync()) {
      return _MissingFile(kind: output.kind);
    }
    if (hide) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          l10n.mediaToolImageHidden,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: GestureDetector(
          onTap: () => ImageViewerPage(images: [output.path]).open(context),
          child: Image.file(
            file,
            fit: BoxFit.contain,
            height: 260,
            errorBuilder: (context, error, stack) =>
                _MissingFile(kind: output.kind),
          ),
        ),
      ),
    );
  }
}

class _AudioTile extends StatelessWidget {
  const _AudioTile({required this.output});

  final MediaOutput output;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final file = File(output.path);
    if (!file.existsSync()) return _MissingFile(kind: output.kind);
    final name = output.path.split('/').last;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: AudioClipPlayer(
        path: output.path,
        builder: (context, button, time) => Row(
          children: [
            button,
            const SizedBox(width: 8),
            Icon(Lucide.AudioLines, size: 16, color: cs.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: AppFontWeights.medium,
                ),
              ),
            ),
            if (time != null)
              Text(
                time,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FileTile extends StatelessWidget {
  const _FileTile({required this.output, required this.icon});

  final MediaOutput output;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    if (!File(output.path).existsSync()) {
      return _MissingFile(kind: output.kind);
    }
    final name = output.path.split('/').last;
    final seconds = output.durationMs == null
        ? null
        : (output.durationMs! / 1000).round();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => OpenFilex.open(output.path, type: output.mime),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              children: [
                Icon(icon, size: 20, color: cs.primary),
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
                        [
                          l10n.mediaToolOpenVideo,
                          if (seconds != null) '${seconds}s',
                        ].join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Lucide.Play, size: 18, color: cs.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MissingFile extends StatelessWidget {
  const _MissingFile({required this.kind});

  final MediaKind kind;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(Lucide.FileQuestion, size: 16, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${l10n.mediaToolFileMissing} (${kind.wireName})',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusNote extends StatelessWidget {
  const _StatusNote({
    required this.icon,
    required this.color,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: color,
                    fontWeight: AppFontWeights.semibold,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
