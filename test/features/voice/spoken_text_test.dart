import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/features/voice/spoken_text.dart';

void main() {
  group('SpokenTextBuffer', () {
    test('holds a partial sentence and emits it once it ends', () {
      final b = SpokenTextBuffer();
      expect(b.add('The capital of France'), '');
      expect(b.add(' is Paris.'), 'The capital of France is Paris.');
    });

    test('strips emphasis and link syntax but keeps the words', () {
      final b = SpokenTextBuffer();
      final spoken = b.add('**Paris** is the capital, see [the map](https://x.test/m).');
      expect(spoken, 'Paris is the capital, see the map.');
    });

    test('drops a fenced code block entirely, across deltas', () {
      final b = SpokenTextBuffer();
      final first = b.add('Here is the code.\n```dart\n');
      b.add('print(1);\n');
      final spoken = b.add('```\nThat is all.');
      expect(first.trim(), 'Here is the code.');
      expect(spoken, 'That is all.');
      expect('$first$spoken'.contains('print'), isFalse);
    });

    test('never reads a URL aloud', () {
      final b = SpokenTextBuffer();
      final spoken = b.add('See https://example.test/a/b?c=d for details.');
      expect(spoken.contains('http'), isFalse);
      expect(spoken.contains('example.test'), isFalse);
    });

    test('splits an enormous unpunctuated clause at the chunk limit', () {
      final b = SpokenTextBuffer(maxChunk: 20);
      final first = b.add('${'a' * 14} ${'b' * 20}');
      expect(first.isNotEmpty, isTrue);
    });

    test('stops speaking once the budget is spent but flushes the tail otherwise', () {
      final b = SpokenTextBuffer(maxChars: 30);
      b.add('This sentence is definitely longer than thirty characters. ');
      expect(b.exhausted, isTrue);
      expect(b.add('More text that must not be spoken.'), '');
      expect(b.finish(), '');
    });

    test('finish() speaks an unterminated tail', () {
      final b = SpokenTextBuffer();
      expect(b.add('No full stop here'), '');
      expect(b.finish(), 'No full stop here');
    });

    test('keeps the terminator: a sentence read without its stop sounds cut off', () {
      final b = SpokenTextBuffer();
      expect(b.add('Really?'), 'Really?');
    });
  });
}
