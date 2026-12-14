/// One finalized utterance and the translation that belongs to it.
class InterpreterTurn {
  InterpreterTurn({
    required this.id,
    required this.source,
    required this.sourceLanguage,
    required this.targetLanguage,
    this.target = '',
  });

  final String id;
  final String source;
  final String sourceLanguage;
  final String targetLanguage;

  String target;
  String? error;

  bool get isTranslating => error == null && target.isEmpty;
  bool get failed => error != null;
}
