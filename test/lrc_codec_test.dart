import 'package:flutter_test/flutter_test.dart';
import 'package:lyricsupdate/lrc_codec.dart';
import 'package:lyricsupdate/lyric_line.dart';

void main() {
  test('formatClock rounds to centiseconds and carries minutes', () {
    expect(formatClock(Duration.zero), '00:00.00');
    expect(formatClock(const Duration(milliseconds: 1994)), '00:01.99');
    expect(formatClock(const Duration(milliseconds: 345)), '00:00.35');
    expect(formatClock(const Duration(milliseconds: 59996)), '01:00.00');
    expect(
      formatClock(const Duration(minutes: 1, seconds: 2, milliseconds: 340)),
      '01:02.34',
    );
    expect(
      formatLrcTimestamp(const Duration(seconds: 3, milliseconds: 20)),
      '[00:03.02]',
    );
  });

  test('encode and parse keep line order and skip blanks', () {
    final lines = [
      LyricLine(
        'First',
        timestamp: const Duration(seconds: 1, milliseconds: 200),
      ),
      LyricLine(''),
      LyricLine('Second', timestamp: const Duration(seconds: 4)),
      LyricLine('Skipped'),
    ];

    final encoded = encodeLrc('My Song', lines);
    expect(encoded, '[ti:My Song]\n[00:01.20]First\n[00:04.00]Second\n');

    final cues = parseLrc(encoded);
    expect(cues.map((cue) => cue.text), ['First', 'Second']);
    expect(cues.first.time, const Duration(seconds: 1, milliseconds: 200));
  });

  test('parse ignores metadata and matches repeated lines in order', () {
    const source = '''
[ti:Demo]
[ar:Someone]
[offset:200]
[00:01.50]Hello
[00:02.00]World
[00:03:25]Hello
''';
    final cues = parseLrc(source);
    expect(cues, hasLength(3));
    expect(cues[0].time, const Duration(milliseconds: 1500));
    expect(cues[2].time, const Duration(seconds: 3, milliseconds: 250));

    final lines = [
      LyricLine('Hello'),
      LyricLine(''),
      LyricLine('World'),
      LyricLine('Hello'),
    ];
    expect(applyLrc(lines, cues), 3);
    expect(lines[0].timestamp, const Duration(milliseconds: 1500));
    expect(lines[2].timestamp, const Duration(seconds: 2));
    expect(lines[3].timestamp, const Duration(seconds: 3, milliseconds: 250));
  });

  test(
    'timestamp offsets shift timed lines and floor negative times at zero',
    () {
      final lines = [
        LyricLine(
          'First',
          timestamp: const Duration(seconds: 3, milliseconds: 580),
        ),
        LyricLine('Untimed'),
        LyricLine('', timestamp: const Duration(seconds: 4)),
        LyricLine('Last', timestamp: const Duration(milliseconds: 300)),
      ];

      expect(shiftLyricTimestamps(lines, -50), 2);
      expect(formatClock(lines[0].timestamp!), '00:03.08');
      expect(lines[1].timestamp, isNull);
      expect(lines[2].timestamp, const Duration(seconds: 4));
      expect(lines[3].timestamp, Duration.zero);

      expect(shiftLyricTimestamps(lines, 20), 2);
      expect(formatClock(lines[0].timestamp!), '00:03.28');
      expect(lines[3].timestamp, const Duration(milliseconds: 200));

      expect(shiftLyricTimestamps(lines, -50), 2);
      expect(formatClock(lines[0].timestamp!), '00:02.78');
      expect(lines[3].timestamp, Duration.zero);
    },
  );

  test(
    'lineIndexAt follows the latest timestamp at or before the position',
    () {
      final lines = [
        LyricLine('A', timestamp: const Duration(seconds: 5)),
        LyricLine('B', timestamp: const Duration(seconds: 12)),
        LyricLine('C', timestamp: const Duration(seconds: 12)),
      ];

      expect(lineIndexAt(lines, const Duration(seconds: 4)), isNull);
      expect(lineIndexAt(lines, const Duration(seconds: 5)), 0);
      expect(lineIndexAt(lines, const Duration(seconds: 11)), 0);
      expect(lineIndexAt(lines, const Duration(seconds: 12)), 2);
    },
  );

  test('text decoding accepts Windows newlines and byte-order marks', () {
    final fromUtf8 = lyricLinesFromText(
      decodeTextBytes([
        0xEF,
        0xBB,
        0xBF,
        ...'Hello\r\n\r\nWorld\r\n'.codeUnits,
      ]),
    );
    expect(fromUtf8.map((line) => line.text), ['Hello', '', 'World']);

    final fromUtf16 = lyricLinesFromText(
      decodeTextBytes([0xFF, 0xFE, 0x48, 0x00, 0x69, 0x00, 0x0A, 0x00]),
    );
    expect(fromUtf16.map((line) => line.text), ['Hi']);
  });

  test('parseClock and lrc lines keep the typed time', () {
    expect(
      parseClock('01:02.34'),
      const Duration(minutes: 1, seconds: 2, milliseconds: 340),
    );
    expect(
      parseClock(' 1:02.5 '),
      const Duration(minutes: 1, seconds: 2, milliseconds: 500),
    );
    expect(parseClock('00:61.00'), isNull);
    expect(parseClock('nope'), isNull);

    final lines = lyricLinesFromLrc(
      '[ti:Demo]\n[00:01.00]Hello\n\n[00:02.50]World\n',
    );
    expect(lines.map((line) => line.text), ['Hello', 'World']);
    expect(lines[0].timestamp, const Duration(seconds: 1));
    expect(lines[1].timestamp, const Duration(milliseconds: 2500));
  });
}
