/// One row from the plain-text lyrics file.
class LyricLine {
  LyricLine(this.text, {this.timestamp});

  /// Lyric text with surrounding whitespace removed. Blank lines stay in the
  /// list so the on-screen spacing matches the text file.
  final String text;

  Duration? timestamp;

  bool get isBlank => text.isEmpty;
}
