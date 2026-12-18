import '../../interpreter/services/interpreter_prompt.dart'
    show promptLanguageName;
import 'agent_turn.dart';

/// The spoken-style instruction for every agent turn.
///
/// Voice has no scrollback: a paragraph of markdown read aloud is noise. The
/// prompt asks for plain, short, spoken sentences and leaves the language open
/// so the model answers in whatever language the user just used.
const String agentSystemPrompt =
    '''You are a helpful voice assistant in a spoken conversation.
Answer in 1 to 3 short sentences.
Write plain speech only: no markdown, no lists, no headings, no code blocks, no URLs unless the user asks.
Reply in the same language as the user's last message.
If the user asks for more detail, give it briefly and offer to continue.''';

/// Fills in the reply language when the user pinned one.
String renderAgentSystemPrompt(
  String? template, {
  required String replyLanguage,
}) {
  final base = (template == null || template.trim().isEmpty)
      ? agentSystemPrompt
      : template.trim();
  if (replyLanguage.isEmpty || replyLanguage == 'auto') return base;
  return '$base\nAlways reply in ${promptLanguageName(replyLanguage)}.';
}

/// The chat messages for one agent turn.
///
/// Earlier turns travel as plain user/assistant pairs, so the model sees the
/// real conversation instead of a translated context block. Failed turns and
/// turns still waiting for a reply carry nothing worth sending.
List<Map<String, dynamic>> buildAgentMessages({
  required String systemPrompt,
  required List<AgentTurn> history,
  required String userText,
}) {
  final messages = <Map<String, dynamic>>[
    {'role': 'system', 'content': systemPrompt},
  ];
  for (final turn in history) {
    final reply = turn.reply.trim();
    if (turn.failed || reply.isEmpty) continue;
    messages.add({'role': 'user', 'content': turn.user});
    messages.add({'role': 'assistant', 'content': reply});
  }
  messages.add({'role': 'user', 'content': userText});
  return messages;
}
