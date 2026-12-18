/// One user utterance and the reply that belongs to it.
class AgentTurn {
  AgentTurn({required this.id, required this.user});

  final String id;
  final String user;

  String reply = '';
  String? error;

  bool get isThinking => error == null && reply.isEmpty;
  bool get failed => error != null;
}
