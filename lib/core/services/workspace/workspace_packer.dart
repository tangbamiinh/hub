import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../utils/token_estimator.dart';

/// Directories that never belong in a packed context.
const Set<String> kPackedWorkspaceIgnoredDirectories = {
  '.git',
  '.gradle',
  '.dart_tool',
  '.idea',
  '.venv',
  '.next',
  'build',
  'dist',
  'node_modules',
  'Pods',
  '__pycache__',
  'target',
};

/// One file the packer looked at, included or not.
class PackedFile {
  const PackedFile({
    required this.path,
    required this.bytes,
    required this.includedBytes,
    required this.estimatedTokens,
    this.skipReason,
    this.elidedChars = 0,
  });

  /// Path relative to the workspace root, always with `/` separators.
  final String path;

  /// Size on disk.
  final int bytes;

  /// Bytes written into the packed text, including the header line.
  final int includedBytes;

  /// Tokens the included part of this file costs.
  final int estimatedTokens;

  /// Why the file was left out, or null when it was packed.
  final String? skipReason;

  /// Characters dropped by head and tail elision.
  final int elidedChars;

  bool get included => skipReason == null;
}

/// A whole workspace flattened into one prompt-ready string.
class PackedWorkspace {
  const PackedWorkspace({
    required this.rootName,
    required this.text,
    required this.files,
    required this.budgetExhausted,
  });

  final String rootName;

  /// The packed text: a header per file, then its content.
  final String text;

  final List<PackedFile> files;

  /// True when the token budget stopped the walk before the tree ended.
  final bool budgetExhausted;

  int get estimatedTokens => estimateTokens(text);

  int get totalBytes => files.fold(0, (sum, f) => sum + f.bytes);

  int get packedBytes => files.fold(0, (sum, f) => sum + f.includedBytes);

  int get elidedChars => files.fold(0, (sum, f) => sum + f.elidedChars);

  List<PackedFile> get includedFiles =>
      files.where((f) => f.included).toList(growable: false);

  List<PackedFile> get skippedFiles =>
      files.where((f) => !f.included).toList(growable: false);
}

/// Flattens a directory into a single text block for a long-context request.
///
/// The policy is deterministic so a packed context can be diffed and cached:
/// files are visited in path order, ignored directories are skipped, binaries
/// and oversized files are dropped with a reason, and long text keeps its head
/// and tail. No model is involved, so the same tree always packs to the same
/// bytes.
///
/// When anything is left out, the text ends with a `# not packed` trailer
/// naming each reason, its file count and the first few paths — otherwise a
/// reader of the packed text cannot tell a complete project from a truncated
/// one. The trailer is charged against [maxTotalTokens] and degrades to the
/// counts alone (or nothing) when the budget leaves no room for it.
class WorkspacePacker {
  const WorkspacePacker({
    this.fullPaths = const {},
    this.maxFileBytes = 256 * 1024,
    this.maxTotalTokens = 3800000,
    this.elideAbove = 24 * 1024,
    this.elideHead = 16 * 1024,
    this.elideTail = 8 * 1024,
    this.ignoredDirectories = kPackedWorkspaceIgnoredDirectories,
  });

  /// Paths listed per skip reason in the trailer.
  static const int trailerPathsPerReason = 40;

  /// Explicit workspace-relative text files to keep intact, up to 1 MiB.
  /// These files still count against the same total budget.
  final Set<String> fullPaths;

  /// Default size limit for files not explicitly selected.
  final int maxFileBytes;

  /// Hard ceiling for the packed text, counted with [estimateTokens].
  final int maxTotalTokens;

  /// Above this size a text file keeps only its head and tail.
  final int elideAbove;

  final int elideHead;
  final int elideTail;
  final Set<String> ignoredDirectories;

  static const String elisionMarker = '[… %d chars elided …]';

  Future<PackedWorkspace> pack(Directory root) async {
    final files = <PackedFile>[];
    final buffer = StringBuffer()
      ..writeln('# workspace: ${p.basename(root.path)}')
      ..writeln();
    var usedTokens = estimateTokens(buffer.toString());
    var exhausted = false;

    final paths = <String>[];
    if (await root.exists()) {
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) paths.add(entity.path);
      }
    }
    paths.sort();

    for (final path in paths) {
      final rel = p.relative(path, from: root.path).replaceAll(r'\', '/');
      if (_isIgnored(rel)) continue;
      final length = await File(path).length();
      if (exhausted) {
        files.add(
          PackedFile(
            path: rel,
            bytes: length,
            includedBytes: 0,
            estimatedTokens: 0,
            skipReason: 'budget exhausted',
          ),
        );
        continue;
      }
      final full = fullPaths.contains(rel);
      final limit = full ? 1024 * 1024 : maxFileBytes;
      if (length > limit) {
        files.add(
          PackedFile(
            path: rel,
            bytes: length,
            includedBytes: 0,
            estimatedTokens: 0,
            skipReason: 'larger than $limit bytes',
          ),
        );
        continue;
      }
      final bytes = await File(path).readAsBytes();
      if (_looksBinary(bytes)) {
        files.add(
          PackedFile(
            path: rel,
            bytes: length,
            includedBytes: 0,
            estimatedTokens: 0,
            skipReason: 'binary',
          ),
        );
        continue;
      }
      final body = _decode(bytes);
      final elided = !full && body.length > elideAbove
          ? body.length - elideHead - elideTail
          : 0;
      final shaped = elided > 0
          ? '${body.substring(0, elideHead)}\n'
                '${elisionMarker.replaceFirst('%d', '$elided')}\n'
                '${body.substring(body.length - elideTail)}'
          : body;
      final bodyText = shaped.endsWith('\n') ? shaped : '$shaped\n';
      final block = '## $rel ($length B)\n$bodyText\n';
      final tokens = estimateTokens(block);
      if (usedTokens + tokens > maxTotalTokens) {
        exhausted = true;
        files.add(
          PackedFile(
            path: rel,
            bytes: length,
            includedBytes: 0,
            estimatedTokens: 0,
            skipReason: 'budget exhausted',
          ),
        );
        continue;
      }
      usedTokens += tokens;
      buffer.write(block);
      files.add(
        PackedFile(
          path: rel,
          bytes: length,
          includedBytes: utf8ByteLength(block),
          estimatedTokens: tokens,
          elidedChars: elided,
        ),
      );
    }

    final included = files.where((f) => f.included).map((f) => f.path).toSet();
    final missing = fullPaths.difference(included).toList()..sort();
    if (missing.isNotEmpty) {
      throw StateError('Cannot include selected files: ${missing.join(', ')}');
    }

    final skipped = files.where((f) => !f.included).toList(growable: false);
    if (skipped.isNotEmpty) {
      buffer.write(_trailer(skipped, maxTotalTokens - usedTokens));
    }

    return PackedWorkspace(
      rootName: p.basename(root.path),
      text: buffer.toString(),
      files: files,
      budgetExhausted: exhausted,
    );
  }

  /// What was left out, as lines that fit in [remainingTokens].
  ///
  /// Counts come first so a tight budget still explains the truncation; the
  /// path lists are dropped line by line once the space runs out.
  String _trailer(List<PackedFile> skipped, int remainingTokens) {
    final lines = <String>[];
    var used = 0;
    void addLine(String line) {
      final cost = estimateTokens('$line\n');
      if (used + cost > remainingTokens) return;
      used += cost;
      lines.add(line);
    }

    final byReason = <String, List<String>>{};
    for (final file in skipped) {
      (byReason[file.skipReason ?? 'skipped'] ??= <String>[]).add(file.path);
    }
    final reasons = byReason.keys.toList()..sort();

    addLine('# not packed');
    for (final reason in reasons) {
      addLine('$reason: ${byReason[reason]!.length}');
    }
    for (final reason in reasons) {
      final paths = byReason[reason]!;
      final shown = paths.take(trailerPathsPerReason).toList();
      final more = paths.length - shown.length;
      addLine(
        '$reason paths: ${shown.join(', ')}${more > 0 ? ', +$more more' : ''}',
      );
    }

    return lines.isEmpty ? '' : '\n${lines.join('\n')}\n';
  }

  bool _isIgnored(String relativePath) {
    final segments = relativePath.split('/');
    for (final segment in segments) {
      if (ignoredDirectories.contains(segment)) return true;
    }
    return false;
  }

  static bool _looksBinary(Uint8List bytes) {
    final limit = bytes.length < 8192 ? bytes.length : 8192;
    for (var i = 0; i < limit; i++) {
      if (bytes[i] == 0) return true;
    }
    return false;
  }

  static String _decode(Uint8List bytes) {
    try {
      return const Utf8Decoder().convert(bytes);
    } on FormatException {
      return const Utf8Decoder(allowMalformed: true).convert(bytes);
    }
  }
}
