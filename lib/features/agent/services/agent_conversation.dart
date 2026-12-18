import 'agent_turn.dart';

/// How much of the earlier conversation rides along with a new turn.
///
/// The context is bounded twice: by turn count so a long chat cannot grow the
/// prompt without end, and by characters so one long answer cannot crowd out
/// the recent turns that make a follow-up question work. Oldest turns go first.
class AgentConversation {
  const AgentConversation({
    this.maxTurns = defaultMaxTurns,
    this.maxCharacters = defaultMaxCharacters,
  });

  static const int defaultMaxTurns = 8;
  static const int defaultMaxCharacters = 8000;

  final int maxTurns;
  final int maxCharacters;

  /// The earlier turns that fit the budget, oldest first.
  List<AgentTurn> selectHistory(List<AgentTurn> turns) {
    if (maxTurns <= 0 || maxCharacters <= 0) return const <AgentTurn>[];
    final picked = <AgentTurn>[];
    var used = 0;
    for (var i = turns.length - 1; i >= 0; i--) {
      final turn = turns[i];
      final reply = turn.reply.trim();
      if (turn.failed || reply.isEmpty) continue;
      if (picked.length >= maxTurns) break;
      final cost = turn.user.length + reply.length;
      if (used + cost > maxCharacters) {
        if (picked.isEmpty) picked.add(_trimTurn(turn, maxCharacters));
        break;
      }
      used += cost;
      picked.add(turn);
    }
    return picked.reversed.toList(growable: false);
  }

  /// A single turn larger than the whole budget: keep both sides readable.
  AgentTurn _trimTurn(AgentTurn turn, int budget) {
    final userBudget = budget ~/ 2;
    final replyBudget = budget - userBudget;
    return AgentTurn(id: turn.id, user: _cut(turn.user, userBudget))
      ..reply = _cut(turn.reply.trim(), replyBudget);
  }

  String _cut(String text, int limit) {
    if (limit <= 0) return '';
    if (text.length <= limit) return text;
    if (limit == 1) return '…';
    return '${text.substring(0, limit - 1)}…';
  }
}
