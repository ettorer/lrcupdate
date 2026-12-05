import 'dart:convert';

import 'lyric_line.dart';

/// A timed line read from an existing .lrc file.
class LrcCue {
  const LrcCue(this.time, this.text);

  final Duration time;
  final String text;
}

final RegExp _timestampPattern = RegExp(
  r'\[(\d+):(\d{1,2})(?:[.:](\d{1,3}))?\]',
);

/// Clock text used on screen and inside .lrc tags, without the brackets.
///
/// Fractional seconds are rounded to the nearest centisecond, which is the
/// precision most lyrics players expect.
String formatClock(Duration duration) {
  var milliseconds = duration.inMilliseconds;
  if (milliseconds < 0) milliseconds = 0;
  final totalCentiseconds = (milliseconds / 10).round();
  final minutes = totalCentiseconds ~/ 6000;
  final seconds = (totalCentiseconds % 6000) ~/ 100;
  final centiseconds = totalCentiseconds % 100;
  final minuteText = minutes.toString().padLeft(2, '0');
  final secondText = seconds.toString().padLeft(2, '0');
  final centiText = centiseconds.toString().padLeft(2, '0');
  return '$minuteText:$secondText.$centiText';
}

String formatLrcTimestamp(Duration duration) => '[${formatClock(duration)}]';

/// Reads a time typed like `01:23.40`. Returns null when the text is not a time.
Duration? parseClock(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return null;
  final wrapped = trimmed.startsWith('[') ? trimmed : '[$trimmed]';
  final match = _timestampPattern.firstMatch(wrapped);
  if (match == null || match.start != 0 || match.end != wrapped.length) {
    return null;
  }
  return _timeFromMatch(match);
}

String encodeLrc(String title, List<LyricLine> lines) {
  final safeTitle = title.replaceAll(RegExp(r'[\r\n\[\]]'), ' ').trim();
  final buffer = StringBuffer()
    ..writeln('[ti:${safeTitle.isEmpty ? 'Untitled' : safeTitle}]');
  for (final line in lines) {
    final timestamp = line.timestamp;
    if (timestamp == null || line.isBlank) continue;
    buffer.writeln('${formatLrcTimestamp(timestamp)}${line.text}');
  }
  return buffer.toString();
}

List<LrcCue> parseLrc(String content) {
  final cues = <LrcCue>[];
  for (final raw in content.split(RegExp(r'\r?\n'))) {
    final matches = _timestampPattern.allMatches(raw).toList();
    if (matches.isEmpty) continue;
    final prefix = raw.substring(0, matches.first.start).trim();
    if (prefix.isNotEmpty) continue;

    final text = raw.substring(matches.last.end).trim();
    for (final match in matches) {
      final time = _timeFromMatch(match);
      if (time == null) continue;
      cues.add(LrcCue(time, text));
    }
  }
  return cues;
}

/// Copies timestamps onto [lines] by matching lyric text in order.
///
/// Repeated lines, such as a chorus, receive the next matching cue instead of
/// all receiving the first one. Returns how many lines were timed.
int applyLrc(List<LyricLine> lines, List<LrcCue> cues) {
  var cueIndex = 0;
  var matched = 0;
  for (final line in lines) {
    if (line.isBlank) continue;
    for (var index = cueIndex; index < cues.length; index++) {
      if (cues[index].text.trim() != line.text) continue;
      line.timestamp = cues[index].time;
      cueIndex = index + 1;
      matched++;
      break;
    }
  }
  return matched;
}

/// Adds [offsetCentiseconds] (hundredths of a second) to timed, non-blank
/// lines, flooring times at zero.
int shiftLyricTimestamps(List<LyricLine> lines, int offsetCentiseconds) {
  final offset = Duration(milliseconds: offsetCentiseconds * 10);
  var updated = 0;
  for (final line in lines) {
    final timestamp = line.timestamp;
    if (timestamp == null || line.isBlank) continue;
    final shifted = timestamp + offset;
    line.timestamp = shifted < Duration.zero ? Duration.zero : shifted;
    updated++;
  }
  return updated;
}

/// Latest timed line whose timestamp is at or before [position].
int? lineIndexAt(List<LyricLine> lines, Duration position) {
  int? index;
  Duration? best;
  for (var i = 0; i < lines.length; i++) {
    final time = lines[i].timestamp;
    if (time == null || time > position) continue;
    if (best == null || time >= best) {
      best = time;
      index = i;
    }
  }
  return index;
}

/// Lyric rows stored in an .lrc file, in file order, with their timestamps.
List<LyricLine> lyricLinesFromLrc(String content) {
  return [
    for (final cue in parseLrc(content))
      if (cue.text.trim().isNotEmpty)
        LyricLine(cue.text.trim(), timestamp: cue.time),
  ];
}

List<LyricLine> lyricLinesFromText(String text) {
  final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final parts = normalized.split('\n');
  if (parts.isNotEmpty && parts.last.isEmpty) {
    parts.removeLast();
  }
  return [for (final part in parts) LyricLine(part.trim())];
}

String decodeTextBytes(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return String.fromCharCodes(
      _utf16Units(bytes.sublist(2), littleEndian: true),
    );
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return String.fromCharCodes(
      _utf16Units(bytes.sublist(2), littleEndian: false),
    );
  }
  return utf8.decode(bytes, allowMalformed: true);
}

Duration? _timeFromMatch(RegExpMatch match) {
  final minutes = int.tryParse(match.group(1)!);
  final seconds = int.tryParse(match.group(2)!);
  if (minutes == null || seconds == null || seconds > 59) return null;

  final fraction = match.group(3);
  var milliseconds = 0;
  if (fraction != null && fraction.isNotEmpty) {
    if (fraction.length >= 3) {
      milliseconds = int.parse(fraction.substring(0, 3));
    } else if (fraction.length == 2) {
      milliseconds = int.parse(fraction) * 10;
    } else {
      milliseconds = int.parse(fraction) * 100;
    }
  }
  return Duration(
    minutes: minutes,
    seconds: seconds,
    milliseconds: milliseconds,
  );
}

List<int> _utf16Units(List<int> bytes, {required bool littleEndian}) {
  final units = <int>[];
  for (var index = 0; index + 1 < bytes.length; index += 2) {
    final hi = littleEndian ? bytes[index + 1] : bytes[index];
    final lo = littleEndian ? bytes[index] : bytes[index + 1];
    units.add((hi << 8) | lo);
  }
  return units;
}
