import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/features/agent/services/agent_prompt.dart';
import 'package:Kelivo/features/agent/services/agent_turn.dart';

void main() {
  test('builds system, finished turns, then the current user turn', () {
    final ok = AgentTurn(id: '1', user: 'what is a hash table?')
      ..reply = 'A key-value structure.';
    final failed = AgentTurn(id: '2', user: 'bad turn')..error = 'network';
    final pending = AgentTurn(id: '3', user: 'still waiting');

    final messages = buildAgentMessages(
      systemPrompt: 'system',
      history: [ok, failed, pending],
      userText: 'and a tree?',
    );

    expect(messages, [
      {'role': 'system', 'content': 'system'},
      {'role': 'user', 'content': 'what is a hash table?'},
      {'role': 'assistant', 'content': 'A key-value structure.'},
      {'role': 'user', 'content': 'and a tree?'},
    ]);
  });

  test('appendAgentVoicePrompt keeps shared prompt and rules intact', () {
    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': 'Assistant prompt.\n\n<user_memory/>'},
      {'role': 'user', 'content': 'hi'},
    ];
    appendAgentVoicePrompt(messages, template: null, replyLanguage: 'vi');
    expect(
      messages.first['content'],
      'Assistant prompt.\n\n<user_memory/>\n\n'
      '$agentSystemPrompt\nAlways reply in Vietnamese.',
    );
    expect(messages.last, {'role': 'user', 'content': 'hi'});
  });

  test('appendAgentVoicePrompt inserts a system message when absent', () {
    final messages = <Map<String, dynamic>>[
      {'role': 'user', 'content': 'hi'},
    ];
    appendAgentVoicePrompt(messages, template: 'custom', replyLanguage: 'auto');
    expect(messages.first, {'role': 'system', 'content': 'custom'});
    expect(messages.last, {'role': 'user', 'content': 'hi'});
  });

  test(
    'renderAgentSystemPrompt keeps the default and appends a fixed language',
    () {
      expect(
        renderAgentSystemPrompt(null, replyLanguage: 'auto'),
        agentSystemPrompt,
      );
      expect(
        renderAgentSystemPrompt('', replyLanguage: 'auto'),
        agentSystemPrompt,
      );
      expect(
        renderAgentSystemPrompt(null, replyLanguage: 'vi'),
        '$agentSystemPrompt\nAlways reply in Vietnamese.',
      );
      expect(
        renderAgentSystemPrompt('custom', replyLanguage: 'zh'),
        'custom\nAlways reply in Chinese.',
      );
    },
  );
}
