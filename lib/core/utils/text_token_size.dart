/// Pure-Dart token counting for plain text.
///
/// Kept free of Flutter imports so command-line tools can price a text without
/// booting the app: `dart run tool/pack_workspace.dart` uses this file, while
/// the app imports the same symbols through `token_estimator.dart`.

/// Four UTF-8 bytes per token, rounded up, as in the Codex text estimator.
/// Count scalars in place so a large attachment needs no encoded byte buffer.
int estimateTokens(String text) =>
    estimateTokensFromBytes(utf8ByteLength(text));

int estimateTokensFromBytes(int bytes) => (bytes + 3) ~/ 4;

int utf8ByteLength(String text) {
  var bytes = 0;
  for (final rune in text.runes) {
    bytes += switch (rune) {
      <= 0x7F => 1,
      <= 0x7FF => 2,
      <= 0xFFFF => 3,
      _ => 4,
    };
  }
  return bytes;
}

/// Count a streamed text as a single string, including surrogate pairs split
/// across two deltas. Rounding is applied once, at the point of use.
class TokenTextSize {
  int _bytes = 0;
  bool _endsWithHighSurrogate = false;

  int get bytes => _bytes;

  int get tokens => estimateTokensFromBytes(_bytes);

  void add(String text) {
    if (text.isEmpty) return;
    _bytes += utf8ByteLength(text);
    final first = text.codeUnitAt(0);
    if (_endsWithHighSurrogate && first >= 0xdc00 && first <= 0xdfff) {
      // The two unmatched halves were priced at three bytes each, the pair at four.
      _bytes -= 2;
    }
    final last = text.codeUnitAt(text.length - 1);
    _endsWithHighSurrogate = last >= 0xd800 && last <= 0xdbff;
  }
}
