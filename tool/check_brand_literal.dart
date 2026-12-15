// Rejects a hard-coded product name.
//
// The name lives in `lib/utils/app_brand.dart` as `kAppName`, and in
// `lib/l10n/*.arb` as the `{appName}` placeholder. Any other occurrence is a
// second source of truth that the next rename has to find by hand.
//
// Run: dart run tool/check_brand_literal.dart
import 'dart:convert';
import 'dart:io';

const _brandSource = 'lib/utils/app_brand.dart';

/// Directories that hold hand-written code and tests.
const _roots = ['lib', 'test', 'integration_test', 'tool'];

/// Generated files and the constant itself.
bool _isExempt(String path) {
  if (path == _brandSource) return true;
  final name = path.split('/').last;
  if (name.endsWith('.g.dart') || name.endsWith('.freezed.dart')) return true;
  if (path.startsWith('lib/l10n/') && name.startsWith('app_localizations')) {
    return true;
  }
  return false;
}

String _readBrand() {
  final source = File(_brandSource).readAsStringSync();
  final match = RegExp(r"kAppName\s*=\s*'([^']*)'").firstMatch(source);
  if (match == null) {
    stderr.writeln('$_brandSource: kAppName is missing');
    exit(2);
  }
  return match.group(1)!;
}

Iterable<File> _dartFiles(String root) {
  final directory = Directory(root);
  if (!directory.existsSync()) return const [];
  return directory
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((file) => file.path.endsWith('.dart'))
      .where((file) => !_isExempt(file.path));
}

void main() {
  final brand = _readBrand();
  final problems = <String>[];

  for (final root in _roots) {
    for (final file in _dartFiles(root)) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains(brand)) {
          problems.add(
            '${file.path}:${i + 1}: literal "$brand"; '
            'use kAppName from $_brandSource',
          );
        }
      }
    }
  }

  final arbDirectory = Directory('lib/l10n');
  if (arbDirectory.existsSync()) {
    for (final file in arbDirectory.listSync().whereType<File>()) {
      if (!file.path.endsWith('.arb')) continue;
      final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      for (final entry in data.entries) {
        if (entry.key.startsWith('@')) continue;
        if ('${entry.value}'.contains(brand)) {
          problems.add(
            '${file.path}:${entry.key}: literal "$brand"; '
            'use the {appName} placeholder',
          );
        }
      }
    }
  }

  if (problems.isEmpty) {
    stdout.writeln('Brand guard: clean');
    return;
  }
  problems.forEach(stderr.writeln);
  stderr.writeln('Brand guard: ${problems.length} problem(s)');
  exit(1);
}
