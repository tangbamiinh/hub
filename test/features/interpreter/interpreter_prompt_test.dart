import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/features/interpreter/services/interpreter_prompt.dart';
import 'package:Kelivo/features/interpreter/services/interpreter_turn.dart';

InterpreterTurn _turn(
  int id,
  String source, {
  required String target,
  String sourceLanguage = 'vi',
  String targetLanguage = 'en',
}) {
  return InterpreterTurn(
    id: 'turn-$id',
    source: source,
    sourceLanguage: sourceLanguage,
    targetLanguage: targetLanguage,
    target: target,
  );
}

void main() {
  group('renderInterpreterPrompt', () {
    test('fills every placeholder', () {
      final prompt = renderInterpreterPrompt(
        interpreterPrompt,
        sourceText: 'cho tôi một bàn',
        sourceLanguage: 'vi',
        targetLanguage: 'en',
      );
      expect(prompt, contains('from Vietnamese into English'));
      expect(
        prompt,
        contains('<source_text>\ncho tôi một bàn\n</source_text>'),
      );
    });

    test('does not re-substitute placeholders inside the transcript', () {
      final prompt = renderInterpreterPrompt(
        interpreterPrompt,
        sourceText: 'say {target_lang} please',
        sourceLanguage: 'en',
        targetLanguage: 'vi',
      );
      expect(prompt, contains('say {target_lang} please'));
    });

    test('names the source language instead of guessing', () {
      final prompt = renderInterpreterPrompt(
        'from {source_lang} into {target_lang}',
        sourceText: 'x',
        sourceLanguage: 'auto',
        targetLanguage: 'zh',
      );
      expect(prompt, 'from the source language into Chinese');
    });

    test('falls back to the code for an unknown language', () {
      expect(promptLanguageName('tlh'), 'tlh');
    });
  });

  group('selectInterpreterContext', () {
    test('keeps the nearest turns, oldest first', () {
      final turns = [
        _turn(1, 'một', target: 'one'),
        _turn(2, 'hai', target: 'two'),
        _turn(3, 'ba', target: 'three'),
      ];
      final picked = selectInterpreterContext(
        turns,
        current: _turn(4, 'bốn', target: 'four'),
        maxTurns: 2,
        maxCharacters: 500,
      );
      expect([for (final turn in picked) turn.source], ['hai', 'ba']);
    });

    test('skips turns without a translation', () {
      final failed = _turn(2, 'hai', target: '');
      final turns = [_turn(1, 'một', target: 'one'), failed];
      final picked = selectInterpreterContext(
        turns,
        current: _turn(3, 'ba', target: 'three'),
        maxTurns: 3,
        maxCharacters: 500,
      );
      expect([for (final turn in picked) turn.source], ['một']);
    });

    test('truncates the turn that would overflow instead of dropping all', () {
      final long = _turn(2, 'a' * 400, target: 'b' * 400);
      final turns = [_turn(1, 'một', target: 'one'), long];
      final picked = selectInterpreterContext(
        turns,
        current: _turn(3, 'ba', target: 'three'),
        maxTurns: 3,
        maxCharacters: 300,
      );
      expect(picked, hasLength(1));
      expect(picked.single.source.length, lessThan(200));
      expect(picked.single.source, endsWith('…'));
    });

    test('returns nothing when the context is switched off', () {
      final turns = [_turn(1, 'một', target: 'one')];
      expect(
        selectInterpreterContext(
          turns,
          current: _turn(2, 'hai', target: 'two'),
          maxTurns: 0,
          maxCharacters: 800,
        ),
        isEmpty,
      );
    });
  });

  group('buildInterpreterMessages', () {
    test('sends a bare user message when there is no context', () {
      final messages = buildInterpreterMessages(prompt: 'p', recent: const []);
      expect(messages, [
        {'role': 'user', 'content': 'p'},
      ]);
    });

    test('carries both languages of each turn in a system block', () {
      final messages = buildInterpreterMessages(
        prompt: 'p',
        recent: [
          _turn(1, 'cho tôi một bàn', target: 'a table for me'),
          _turn(
            2,
            'for four',
            target: 'bốn người',
            sourceLanguage: 'en',
            targetLanguage: 'vi',
          ),
        ],
      );
      expect(messages.first['role'], 'system');
      final block = messages.first['content']!;
      expect(block, contains('Vietnamese: cho tôi một bàn'));
      expect(block, contains('English: a table for me'));
      expect(block, contains('English: for four'));
      expect(block, contains('Vietnamese: bốn người'));
      expect(messages.last, {'role': 'user', 'content': 'p'});
    });
  });

  group('SentenceChunker', () {
    test('releases a sentence once its terminator arrives', () {
      final chunker = SentenceChunker();
      expect(chunker.add('Please reserve a table'), isEmpty);
      expect(chunker.add(' for four tonight. And'), [
        'Please reserve a table for four tonight.',
      ]);
      expect(chunker.flush(), ['And']);
    });

    test('keeps decimals and abbreviations intact', () {
      final chunker = SentenceChunker();
      expect(chunker.add('It costs 3.5 dollars'), isEmpty);
      expect(chunker.add(' in total. '), ['It costs 3.5 dollars in total.']);
    });

    test('handles CJK terminators without a following space', () {
      final chunker = SentenceChunker();
      expect(chunker.add('请预订一张四人桌。'), ['请预订一张四人桌。']);
    });

    test('splits CJK sentences that arrive in one delta', () {
      final chunker = SentenceChunker();
      expect(chunker.add('请预订一张四人桌。我要靠窗的位置。'), [
        '请预订一张四人桌。',
        '我要靠窗的位置。',
      ]);
    });

    test('holds back a fragment too short to speak', () {
      final chunker = SentenceChunker();
      expect(chunker.add('OK.'), isEmpty);
      expect(chunker.flush(), ['OK.']);
    });
  });
}
