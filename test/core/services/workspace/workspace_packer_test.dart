import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/core/services/workspace/workspace_packer.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('kelivo_packer_');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<File> write(String name, String content) async {
    final file = File('${tmp.path}/$name');
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    return file;
  }

  group('WorkspacePacker', () {
    test(
      'keeps selected oversized text intact without changing defaults',
      () async {
        await write(
          'selected.dart',
          'a' * 270000 + '\nkeep this middle line\n' + 'z' * 9000,
        );
        await write('ordinary.dart', 'b' * 270000);
        final result = await const WorkspacePacker(
          fullPaths: {'selected.dart'},
        ).pack(tmp);
        expect(result.text, contains('keep this middle line'));
        expect(result.includedFiles.single.path, 'selected.dart');
        expect(result.includedFiles.single.elidedChars, 0);
        expect(result.skippedFiles.single.path, 'ordinary.dart');
        expect(
          (await const WorkspacePacker().pack(tmp)).includedFiles,
          isEmpty,
        );
      },
    );

    test('fails if a selected file cannot fit or is missing', () async {
      await write('selected.dart', 'a' * 1000);
      await expectLater(
        const WorkspacePacker(
          maxTotalTokens: 100,
          fullPaths: {'selected.dart'},
        ).pack(tmp),
        throwsStateError,
      );
      await expectLater(
        const WorkspacePacker(fullPaths: {'missing.dart'}).pack(tmp),
        throwsStateError,
      );
    });

    test('packs files in path order with a header each', () async {
      await write('b.dart', 'void b() {}\n');
      await write('a.dart', 'void a() {}\n');
      await write('lib/c.dart', 'void c() {}\n');

      final pack = await const WorkspacePacker().pack(tmp);

      expect(pack.files.map((f) => f.path), ['a.dart', 'b.dart', 'lib/c.dart']);
      expect(pack.text, contains('## a.dart (12 B)'));
      expect(pack.text, contains('void a() {}'));
      expect(
        pack.text.indexOf('a.dart'),
        lessThan(pack.text.indexOf('b.dart')),
      );
      expect(pack.estimatedTokens, greaterThan(0));
      expect(pack.budgetExhausted, isFalse);
    });

    test('skips ignored directories such as .git and build', () async {
      await write('.git/config', '[core]\n');
      await write('build/out.txt', 'artifact\n');
      await write('node_modules/dep/index.js', 'module\n');
      await write('src/main.dart', 'main() {}\n');

      final pack = await const WorkspacePacker().pack(tmp);

      expect(pack.includedFiles.map((f) => f.path), ['src/main.dart']);
      expect(pack.skippedFiles, isEmpty);
    });

    test('skips binary files', () async {
      final file = File('${tmp.path}/logo.bin');
      await file.writeAsBytes(<int>[0x89, 0x50, 0x4e, 0x47, 0x00, 0x1a]);
      await write('readme.md', '# hi\n');

      final pack = await const WorkspacePacker().pack(tmp);

      final binary = pack.files.firstWhere((f) => f.path == 'logo.bin');
      expect(binary.included, isFalse);
      expect(binary.skipReason, 'binary');
      expect(pack.includedFiles.map((f) => f.path), ['readme.md']);
    });

    test('skips a file larger than maxFileBytes', () async {
      await write('big.txt', 'x' * 4096);
      await write('small.txt', 'x');

      final pack = await const WorkspacePacker(maxFileBytes: 1024).pack(tmp);

      final big = pack.files.firstWhere((f) => f.path == 'big.txt');
      expect(big.skipReason, contains('larger than 1024 bytes'));
    });

    test('elides the middle of a long file and keeps head and tail', () async {
      final body = '${'A' * 3000}MIDDLE${'Z' * 3000}';
      await write('long.txt', body);

      final pack = await const WorkspacePacker(
        elideAbove: 1024,
        elideHead: 512,
        elideTail: 256,
      ).pack(tmp);

      final long = pack.files.single;
      expect(long.elidedChars, body.length - 512 - 256);
      expect(pack.text, contains('A' * 100));
      expect(pack.text, contains('Z' * 100));
      expect(pack.text, isNot(contains('MIDDLE')));
      expect(pack.text, contains('chars elided'));
    });

    test('stops at the token budget and reports the rest', () async {
      for (var i = 0; i < 6; i++) {
        await write('f$i.txt', 'line $i\n' * 200);
      }

      final pack = await const WorkspacePacker(maxTotalTokens: 400).pack(tmp);

      expect(pack.budgetExhausted, isTrue);
      expect(pack.estimatedTokens, lessThanOrEqualTo(400));
      expect(pack.includedFiles, isNotEmpty);
      expect(
        pack.skippedFiles.every((f) => f.skipReason == 'budget exhausted'),
        isTrue,
      );
    });

    test('trailer names what was left out, inside the budget', () async {
      await write('a.txt', 'kept\n');
      await write('b.txt', 'line\n' * 2000);

      final pack = await const WorkspacePacker(maxTotalTokens: 1200).pack(tmp);

      expect(pack.budgetExhausted, isTrue);
      expect(pack.text, contains('# not packed'));
      expect(pack.text, contains('budget exhausted: 1'));
      expect(pack.text, contains('b.txt'));
      expect(pack.estimatedTokens, lessThanOrEqualTo(1200));
    });

    test('decodes malformed UTF-8 instead of throwing', () async {
      final file = File('${tmp.path}/broken.txt');
      await file.writeAsBytes(<int>[0x61, 0xff, 0xfe, 0x62]);

      final pack = await const WorkspacePacker().pack(tmp);

      expect(pack.includedFiles.map((f) => f.path), ['broken.txt']);
    });

    test('returns an empty pack for a missing directory', () async {
      final pack = await const WorkspacePacker().pack(
        Directory('${tmp.path}/nope'),
      );

      expect(pack.files, isEmpty);
      expect(pack.estimatedTokens, greaterThan(0));
    });

    test('is deterministic across runs', () async {
      await write('x.txt', 'same bytes\n');
      await write('y.txt', utf8.decode(<int>[0xE1, 0xBA, 0xA1]));

      const packer = WorkspacePacker();
      final first = await packer.pack(tmp);
      final second = await packer.pack(tmp);

      expect(first.text, second.text);
      expect(first.estimatedTokens, second.estimatedTokens);
    });
  });
}
