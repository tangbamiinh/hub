// ignore_for_file: avoid_print

import 'dart:io';

import 'package:Kelivo/core/services/workspace/workspace_packer.dart';

/// Packs a directory into one prompt-ready text file.
///
/// Usage:
///   dart run tool/pack_workspace.dart `<directory>` [--max-tokens=N] [--include-full=relative/path] [--out=file]
///
/// The same file is always produced for the same tree, so a repeated request
/// hits the provider's prefix cache.
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
      'usage: dart run tool/pack_workspace.dart <directory> '
      '[--max-tokens=N] [--include-full=relative/path] [--out=file]',
    );
    exitCode = 64;
    return;
  }
  final directory = Directory(args.first);
  var maxTokens = 3800000;
  String? out;
  final fullPaths = <String>{};
  for (final arg in args.skip(1)) {
    if (arg.startsWith('--max-tokens=')) {
      maxTokens = int.parse(arg.substring('--max-tokens='.length));
    } else if (arg.startsWith('--include-full=')) {
      fullPaths.add(arg.substring('--include-full='.length));
    } else if (arg.startsWith('--out=')) {
      out = arg.substring('--out='.length);
    }
  }

  final packer = WorkspacePacker(
    maxTotalTokens: maxTokens,
    fullPaths: fullPaths,
  );
  final PackedWorkspace pack;
  try {
    pack = await packer.pack(directory);
  } on StateError catch (e) {
    stderr.writeln(e.message);
    exitCode = 1;
    return;
  }

  print('workspace: ${pack.rootName}');
  print('files packed: ${pack.includedFiles.length}');
  print('files skipped: ${pack.skippedFiles.length}');
  print('bytes on disk: ${pack.totalBytes}');
  print('bytes packed: ${pack.packedBytes}');
  print('chars elided: ${pack.elidedChars}');
  print('estimated tokens: ${pack.estimatedTokens}');
  if (pack.budgetExhausted) {
    print('budget exhausted at $maxTokens tokens');
  }
  for (final file in pack.skippedFiles.take(20)) {
    print('  skipped ${file.path}: ${file.skipReason}');
  }

  if (out != null) {
    await File(out).writeAsString(pack.text);
    print('wrote $out');
  }
}
