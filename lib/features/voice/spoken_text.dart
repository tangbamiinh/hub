/// Turns a markdown reply stream into speech.
///
/// Three problems, one class:
///
/// 1. **Markdown read aloud is noise.** "asterisk asterisk" between clauses, URLs spelled out, a
///    code block read line by line. The transcript keeps the markdown; the ear must not get it.
/// 2. **A delta is not a sentence.** Providers emit two or three words at a time, so forwarding
///    deltas is how a TTS gets "It has" / "been the" / "capital" as three utterances with three
///    prosodies. Text is held until a sentence boundary, then handed over whole.
/// 3. **A written answer is too long to speak.** The transcript should keep the full reply, but a
///    call that reads a seven-paragraph answer is a call the user hangs up. Speech stops at a
///    budget and the written answer carries on.
class SpokenTextBuffer {
  SpokenTextBuffer({this.maxChars = 900, this.maxChunk = 320});

  /// Characters spoken before speech stops for this turn. The rest of the reply still lands in the
  /// conversation; it just does not get read out.
  final int maxChars;

  /// A single chunk never exceeds this, even without punctuation: a model that emits one enormous
  /// clause must not become one 30-second utterance with no interruption point.
  final int maxChunk;

  final StringBuffer _pending = StringBuffer();
  int _spoken = 0;
  bool _inFence = false;

  bool get exhausted => _spoken >= maxChars;

  /// Feed a delta; returns the speakable text that is now complete (often empty).
  String add(String delta) {
    if (delta.isEmpty) return '';
    _pending.write(delta);
    final out = StringBuffer();
    while (!exhausted) {
      final chunk = _takeSentence();
      if (chunk == null) break;
      final spoken = _clean(chunk);
      if (spoken.isEmpty) continue;
      out.write(spoken);
      out.write(' ');
      _spoken += spoken.length;
    }
    if (exhausted) _pending.clear();
    return out.toString().trim();
  }

  /// Whatever is left when the turn ends unpunctuated.
  String finish() {
    if (exhausted) return '';
    final rest = _pending.toString();
    _pending.clear();
    if (rest.trim().isEmpty) return '';
    final spoken = _clean(rest);
    if (spoken.isEmpty) return '';
    _spoken += spoken.length;
    return spoken;
  }

  String? _takeSentence() {
    final s = _pending.toString();
    if (s.isEmpty) return null;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      final atBoundary = (c == '.' || c == '!' || c == '?' || c == '。' ||
              c == '！' || c == '？' || c == '\n') &&
          (i + 1 >= s.length || s[i + 1] == ' ' || s[i + 1] == '\n');
      if (atBoundary) {
        // Keep the terminator: a sentence read without its full stop sounds cut off.
        final take = i + 1;
        final head = s.substring(0, take);
        _pending
          ..clear()
          ..write(s.substring(take));
        return head;
      }
    }
    if (s.length > maxChunk) {
      final head = s.substring(0, maxChunk);
      _pending
        ..clear()
        ..write(s.substring(maxChunk));
      return head;
    }
    return null;
  }

  /// Walk the text fence by fence, keeping only what is outside them.
  ///
  /// Deliberately not a split-and-pick-even: the parity of a split is only meaningful when the
  /// chunk *starts* outside a fence, and the interesting case is the chunk that starts inside one
  /// and closes it (that text is speech and must survive).
  String _stripFences(String text) {
    final out = StringBuffer();
    var idx = 0;
    while (idx < text.length) {
      final fence = text.indexOf('```', idx);
      if (fence < 0) {
        if (!_inFence) out.write(text.substring(idx));
        break;
      }
      if (!_inFence) out.write(text.substring(idx, fence));
      _inFence = !_inFence;
      idx = fence + 3;
    }
    return out.toString();
  }

  String _clean(String raw) {
    var text = raw;

    // Fenced code: dropped whole. It is never meant to be heard, and a fence can open in one
    // delta and close in another -- which is why this is state on the buffer, not a per-chunk regex.
    if (text.contains('```')) text = _stripFences(text);
    if (_inFence) return '';

    // Images vanish, links keep their words.
    text = text.replaceAllMapped(
      RegExp(r'!\[[^\]]*\]\([^)]*\)'),
      (_) => '',
    );
    text = text.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]*\)'),
      (m) => m.group(1) ?? '',
    );
    text = text.replaceAll(RegExp(r'<(https?://[^>]+)>'), '');
    text = text.replaceAll(RegExp(r'https?://\S+'), '');
    text = text.replaceAll(RegExp(r'`([^`]*)`'), r'$1');
    text = text.replaceAll(RegExp(r'\*\*|__'), '');
    text = text.replaceAll(RegExp(r'(?<![\w*])\*(?!\s)([^*]+)(?<!\s)\*(?![\w*])'), r'$1');
    text = text.replaceAll(RegExp(r'^\s{0,3}#{1,6}\s+', multiLine: true), '');
    text = text.replaceAll(RegExp(r'^\s{0,3}[-*+]\s+', multiLine: true), '');
    text = text.replaceAll(RegExp(r'^\s{0,3}\d+\.\s+', multiLine: true), '');
    text = text.replaceAll(RegExp(r'^\s{0,3}>\s?', multiLine: true), '');
    text = text.replaceAll(RegExp(r'<[^>]{1,80}>'), '');
    // Table rows and horizontal rules are structure, not speech.
    text = text
        .split('\n')
        .where((line) => !line.contains('|') && !RegExp(r'^\s*[-=_]{3,}\s*$').hasMatch(line))
        .join(' ');
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}
