import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/features/agent/services/agent_conversation.dart';
import 'package:Kelivo/features/agent/services/agent_turn.dart';

AgentTurn _turn(int id, {String? reply}) {
  final turn = AgentTurn(id: 'turn-$id', user: 'user $id');
  turn.reply = reply ?? 'reply $id';
  return turn;
}

void main() {
  test('keeps the latest turns in oldest-first order', () {
    final turns = [_turn(1), _turn(2), _turn(3), _turn(4)];
    const conversation = AgentConversation(maxTurns: 2, maxCharacters: 1000);

    final picked = conversation.selectHistory(turns);

    expect([for (final turn in picked) turn.user], ['user 3', 'user 4']);
  });

  test('drops the oldest turn when the character budget is hit', () {
    final turns = [
      _turn(1, reply: 'b' * 10),
      _turn(2, reply: 'b' * 10),
      _turn(3, reply: 'b' * 10),
    ];
    const conversation = AgentConversation(maxTurns: 10, maxCharacters: 45);

    final picked = conversation.selectHistory(turns);

    expect([for (final turn in picked) turn.id], ['turn-2', 'turn-3']);
  });

  test('skips failed turns and turns without a reply', () {
    final failed = AgentTurn(id: 'failed', user: 'bad')..error = 'network';
    final pending = AgentTurn(id: 'pending', user: 'waiting');
    final turns = [_turn(1), failed, pending, _turn(2)];
    const conversation = AgentConversation();

    final picked = conversation.selectHistory(turns);

    expect([for (final turn in picked) turn.id], ['turn-1', 'turn-2']);
  });

  test('trims a single turn that is larger than the whole budget', () {
    final huge = AgentTurn(id: 'huge', user: 'u' * 80)..reply = 'r' * 400;
    const conversation = AgentConversation(maxTurns: 4, maxCharacters: 100);

    final picked = conversation.selectHistory([huge]);

    expect(picked, hasLength(1));
    expect(picked.single.user.length, lessThanOrEqualTo(50));
    expect(picked.single.reply.length, lessThanOrEqualTo(50));
    expect(picked.single.user, endsWith('…'));
    expect(picked.single.reply, endsWith('…'));
    expect(
      picked.single.user.length + picked.single.reply.length,
      lessThanOrEqualTo(100),
    );
  });

  test('returns nothing when the history budget is off', () {
    const conversation = AgentConversation(maxTurns: 0, maxCharacters: 8000);
    expect(conversation.selectHistory([_turn(1)]), isEmpty);
  });
}
