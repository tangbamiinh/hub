import '../../../core/models/chat_message.dart';
import 'agent_turn.dart';

/// Rebuilds visible voice turns from persisted chat messages.
///
/// Tool-only assistant messages have no text and are skipped. A user message
/// without a completed assistant reply is left out: it was either interrupted
/// before persistence or belongs to a turn that is still being recovered.
List<AgentTurn> agentTurnsFromMessages(Iterable<ChatMessage> messages) {
  final turns = <AgentTurn>[];
  AgentTurn? pending;
  for (final message in messages) {
    final text = message.content.trim();
    if (message.role == 'user') {
      if (text.isEmpty) continue;
      pending = AgentTurn(id: message.id, user: text);
      continue;
    }
    if (message.role != 'assistant' || pending == null || text.isEmpty) {
      continue;
    }
    pending.reply = text;
    turns.add(pending);
    pending = null;
  }
  return turns;
}
