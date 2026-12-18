import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/core/models/chat_message.dart';
import 'package:Kelivo/core/models/message_part.dart';
import 'package:Kelivo/features/agent/services/agent_session.dart';

ChatMessage _message(String id, String role, String text) => ChatMessage(
  id: id,
  role: role,
  parts: [TextPart(text)],
  conversationId: 'voice',
);

void main() {
  test('restores completed user/assistant pairs', () {
    final turns = agentTurnsFromMessages([
      _message('u1', 'user', 'hello'),
      _message('a1', 'assistant', 'hi'),
      _message('u2', 'user', 'what time is it?'),
      _message('a2', 'assistant', 'It is noon.'),
    ]);
    expect(turns, hasLength(2));
    expect(turns[0].id, 'u1');
    expect(turns[0].user, 'hello');
    expect(turns[0].reply, 'hi');
    expect(turns[1].reply, 'It is noon.');
  });

  test('skips tool-only, failed, and blank messages', () {
    final turns = agentTurnsFromMessages([
      _message('u1', 'user', 'first'),
      ChatMessage(
        id: 'a1',
        role: 'assistant',
        parts: const [],
        conversationId: 'voice',
      ),
      _message('u2', 'user', 'second'),
      _message('a2', 'assistant', 'answer'),
      _message('u3', 'user', 'interrupted'),
    ]);
    expect(turns, hasLength(1));
    expect(turns.single.id, 'u2');
    expect(turns.single.reply, 'answer');
  });
}
