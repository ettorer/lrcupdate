import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:haudiotagger/haudiotagger.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import 'lrc_codec.dart';
import 'lyric_line.dart';

enum PlayMode { idle, learning, verifying }

class UserMessage {
  const UserMessage(this.title, this.body);

  final String title;
  final String body;
}

/// Playback, line timings, and the .lrc file for one open song.
class LyricsController extends ChangeNotifier {
  LyricsController() {
    _subscriptions = [
      player.stream.position.listen(_onPosition),
      player.stream.duration.listen(_onDuration),
      player.stream.playing.listen(_onPlaying),
      player.stream.completed.listen(_onCompleted),
      player.stream.error.listen(_onPlayerError),
    ];
    unawaited(player.setPlaylistMode(PlaylistMode.none));
  }

  final Player player = Player(
    configuration: PlayerConfiguration(title: 'Synced Lyrics'),
  );
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    Duration.zero,
  );

  String? mp3Path;
  String? txtPath;
  String? lrcPath;
  String title = '';
  List<LyricLine> lines = [];
  PlayMode mode = PlayMode.idle;
  Duration duration = Duration.zero;
  bool playing = false;
  bool busy = false;
  int? activeIndex;
  int? lastStampedIndex;
  String statusMessage = '';
  int generation = 0;
  int scrollToken = 0;

  late final List<StreamSubscription<dynamic>> _subscriptions;
  UserMessage? _error;
  String? _notice;
  bool _disposed = false;
  bool _suppressErrors = false;
  bool _writing = false;
  bool _holdAtEnd = false;
  Duration _maxPosition = Duration.zero;
  int _playSerial = 0;
  bool _handledCompletion = false;
  int? _anchoredLine;
  Future<void> _saveTail = Future<void>.value();

  bool get hasTrack => mp3Path != null;

  Duration get position => positionListenable.value;

  bool get completed => player.state.completed;

  int get lyricCount => lines.where((line) => !line.isBlank).length;

  int get timedCount => lines.where((line) => line.timestamp != null).length;

  bool get canVerify => timedCount > 0;

  int? get highlightIndex =>
      mode == PlayMode.learning ? lastStampedIndex : activeIndex;

  String? get songFileName => mp3Path == null ? null : p.basename(mp3Path!);

  String? get lyricsFileName => txtPath == null ? null : p.basename(txtPath!);

  String? get lrcFileName => lrcPath == null ? null : p.basename(lrcPath!);

  UserMessage? consumeError() {
    final error = _error;
    _error = null;
    return error;
  }

  String? consumeNotice() {
    final notice = _notice;
    _notice = null;
    return notice;
  }

  Future<bool> lrcFileExists() async {
    final path = lrcPath;
    if (path == null) return false;
    return File(path).exists();
  }

  Future<UserMessage?> openMp3(String selectedPath) async {
    if (busy) return null;
    final textPath = p.setExtension(selectedPath, '.txt');
    final syncedPath = p.setExtension(selectedPath, '.lrc');
    final lrcFile = File(syncedPath);
    final hasLrc = await lrcFile.exists();
    final hasText = await File(textPath).exists();
    String? embeddedLrc;
    if (!hasLrc && !hasText) {
      try {
        embeddedLrc = _lyricsTagValue(
          await Haudiotagger.getCustomTags(selectedPath),
        );
      } catch (error) {
        return UserMessage(
          'Cannot read MP3 tags',
          'Could not read the LYRICS tag.\n$error',
        );
      }
    }
    if (!hasLrc &&
        !hasText &&
        (embeddedLrc == null || embeddedLrc.trim().isEmpty)) {
      return UserMessage(
        'Lyrics file not found',
        'Expected one of these files next to the MP3:\n\n'
            '$syncedPath\n$textPath\n\n'
            'An .lrc file is used when it exists, then a matching .txt file, '
            'then the MP3 LYRICS tag.',
      );
    }

    busy = true;
    _suppressErrors = true;
    _notify();
    final previousPath = mp3Path;
    try {
      final List<LyricLine> parsed;
      final bool fromLrc;
      final bool fromTag;
      if (hasLrc) {
        try {
          parsed = lyricLinesFromLrc(
            decodeTextBytes(await lrcFile.readAsBytes()),
          );
        } on IOException catch (error) {
          return UserMessage(
            'Cannot open',
            'Could not read the lyrics file.\n$error',
          );
        }
        if (parsed.isEmpty) {
          return UserMessage(
            'Lyrics file is empty',
            '${p.basename(syncedPath)} has no timed lyric lines.',
          );
        }
        fromLrc = true;
        fromTag = false;
      } else if (hasText) {
        try {
          parsed = lyricLinesFromText(
            decodeTextBytes(await File(textPath).readAsBytes()),
          );
        } on IOException catch (error) {
          return UserMessage(
            'Cannot open',
            'Could not read the lyrics file.\n$error',
          );
        }
        fromLrc = false;
        fromTag = false;
      } else {
        parsed = lyricLinesFromLrc(embeddedLrc!);
        fromLrc = true;
        fromTag = true;
      }

      final loadedDuration = await _openMedia(selectedPath);
      _playSerial++;
      _holdAtEnd = false;
      _maxPosition = Duration.zero;
      mp3Path = selectedPath;
      txtPath = fromLrc ? null : textPath;
      lrcPath = syncedPath;
      title = p.basenameWithoutExtension(selectedPath);
      lines = parsed;
      mode = PlayMode.idle;
      _anchoredLine = null;
      lastStampedIndex = null;
      duration = loadedDuration;
      _setPosition(Duration.zero);
      activeIndex = lineIndexAt(lines, Duration.zero);
      generation++;
      scrollToken++;
      final count = lyricCount;
      statusMessage = fromTag
          ? 'Loaded $count lines from the MP3 LYRICS tag.'
          : fromLrc
          ? 'Loaded $count lines from ${p.basename(syncedPath)}.'
          : 'Loaded $count lines.';
      return null;
    } catch (error) {
      if (previousPath != null) {
        try {
          await _openMedia(previousPath);
        } catch (_) {}
      }
      return UserMessage('Cannot open', 'Could not play this MP3.\n$error');
    } finally {
      busy = false;
      _notify();
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 400), () {
          if (!_disposed) _suppressErrors = false;
        }),
      );
    }
  }

  Future<void> beginLearn() async {
    if (!hasTrack || busy) return;
    busy = true;
    _holdAtEnd = false;
    _maxPosition = Duration.zero;
    _playSerial++;
    final serial = _playSerial;
    for (final line in lines) {
      line.timestamp = null;
    }
    lastStampedIndex = null;
    activeIndex = null;
    _anchoredLine = null;
    mode = PlayMode.learning;
    scrollToken++;
    statusMessage = 'Click a line when the singer starts it. The .lrc file is written when the track ends.';
    _notify();
    try {
      await _startFromBeginning(serial);
    } catch (error) {
      _error = UserMessage(
        'Playback problem',
        'Could not start playback.\n$error',
      );
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> beginVerify() async {
    if (!hasTrack || busy) return;
    busy = true;
    _holdAtEnd = false;
    _maxPosition = Duration.zero;
    _playSerial++;
    final serial = _playSerial;
    mode = PlayMode.verifying;
    _anchoredLine = null;
    scrollToken++;
    statusMessage = timedCount == 0
        ? 'No timings yet. Use Learn to mark each line.'
        : 'Click a line to seek. While paused or stopped, playback starts there. Click a time to edit it.';
    _notify();
    try {
      await _startFromBeginning(serial);
      if (serial != _playSerial) return;
      activeIndex = lineIndexAt(lines, Duration.zero);
      _notify();
    } catch (error) {
      _error = UserMessage(
        'Playback problem',
        'Could not start playback.\n$error',
      );
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> togglePlayPause() async {
    if (!hasTrack || busy || completed) return;
    try {
      if (player.state.playing) {
        await player.pause();
        return;
      }
      await player.play();
    } catch (error) {
      _error = UserMessage(
        'Playback problem',
        'Could not change playback.\n$error',
      );
      _notify();
    }
  }

  Future<void> stop() async {
    final wasLearning = mode == PlayMode.learning;
    _playSerial++;
    _holdAtEnd = false;
    _maxPosition = Duration.zero;
    mode = PlayMode.idle;
    _anchoredLine = null;
    scrollToken++;
    try {
      await player.pause();
      await player.seek(Duration.zero);
    } catch (error) {
      _error = UserMessage(
        'Playback problem',
        'Could not stop playback.\n$error',
      );
    }
    _setPosition(Duration.zero);
    activeIndex = lineIndexAt(lines, Duration.zero);
    statusMessage = wasLearning
        ? 'Stopped before the end. Timings stay on screen, and the .lrc file was not changed.'
        : 'Stopped.';
    _notify();
  }

  Future<void> seekTo(Duration target, {int? anchorLine}) async {
    _holdAtEnd = false;
    _handledCompletion = false;
    _anchoredLine = anchorLine;
    var next = target < Duration.zero ? Duration.zero : target;
    if (duration > Duration.zero && next > duration) next = duration;
    if (next < _maxPosition) _maxPosition = next;
    await player.seek(next);
    if (_disposed) return;
    _setPosition(next);
    if (anchorLine != null && anchorLine >= 0 && anchorLine < lines.length) {
      activeIndex = anchorLine;
      _notify();
      return;
    }
    _updateActiveLine();
  }

  void updateTimestamp(int index, Duration time) {
    if (mode == PlayMode.learning) return;
    if (index < 0 || index >= lines.length) return;
    final line = lines[index];
    if (line.isBlank) return;
    line.timestamp = time;
    activeIndex = lineIndexAt(lines, position);
    statusMessage = 'Updated ${formatClock(time)} on "${line.text}".';
    _notify();
    _enqueueLrcSave();
  }

  void applyTimestampOffset(int offsetCentiseconds) {
    final updated = shiftLyricTimestamps(lines, offsetCentiseconds);
    activeIndex = lineIndexAt(lines, position);
    statusMessage = updated == 0
        ? 'No timed lines to offset.'
        : 'Applied $offsetCentiseconds centiseconds to $updated timed lines.';
    _notify();
    if (updated > 0) _enqueueLrcSave();
  }

  Future<void> embedLyrics() async {
    final path = mp3Path;
    if (path == null || busy) return;
    if (timedCount == 0) {
      statusMessage = 'No timed lyrics to embed.';
      _notify();
      return;
    }

    busy = true;
    statusMessage = 'Embedding LYRICS tag in the MP3...';
    _notify();
    try {
      await Haudiotagger.setCustomTag(path, 'LYRICS', encodeLrc(title, lines));
      if (_disposed) return;
      final name = p.basename(path);
      statusMessage = 'Embedded LYRICS tag in $name.';
      _notice = 'Embedded LYRICS tag in $name.';
    } catch (error) {
      if (_disposed) return;
      statusMessage = 'Could not embed LYRICS tag.';
      _error = UserMessage(
        'Could not embed lyrics',
        'The MP3 file was not updated.\n$error',
      );
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> exportEmbeddedLyrics({required bool overwrite}) async {
    final mp3 = mp3Path;
    final output = lrcPath;
    if (mp3 == null || output == null || busy) return;

    busy = true;
    statusMessage = 'Reading the MP3 LYRICS tag...';
    _notify();
    try {
      final lyrics = _lyricsTagValue(await Haudiotagger.getCustomTags(mp3));
      if (lyrics == null || lyrics.trim().isEmpty) {
        throw StateError('The MP3 does not contain a LYRICS tag.');
      }
      if (!overwrite && await File(output).exists()) {
        throw StateError(
          '${p.basename(output)} already exists. Confirm overwrite to replace it.',
        );
      }
      await File(output).writeAsString(lyrics, flush: true);
      if (_disposed) return;
      statusMessage = 'Wrote ${p.basename(output)} from the MP3 LYRICS tag.';
      _notice = 'Saved $output';
    } catch (error) {
      if (_disposed) return;
      statusMessage = 'Could not export the MP3 LYRICS tag.';
      _error = UserMessage(
        'Could not export lyrics',
        'The .lrc file was not written.\n$error',
      );
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> onLineTap(int index) async {
    if (index < 0 || index >= lines.length) return;
    final line = lines[index];
    if (line.isBlank) return;

    if (mode == PlayMode.learning) {
      final stamped = player.state.position;
      line.timestamp = stamped;
      lastStampedIndex = index;
      _setPosition(stamped);
      _notify();
      return;
    }

    final timestamp = line.timestamp;
    if (timestamp == null) return;
    final startPlayback = !player.state.playing;
    try {
      if (startPlayback && mode != PlayMode.verifying) {
        _playSerial++;
        _holdAtEnd = false;
        _handledCompletion = false;
        _maxPosition = Duration.zero;
        mode = PlayMode.verifying;
        statusMessage = 'Click a line to seek. While paused or stopped, playback starts there. Click a time to edit it.';
        _notify();
      }
      await seekTo(timestamp, anchorLine: index);
      if (startPlayback && !_disposed && mode == PlayMode.verifying) {
        await player.play();
      }
    } catch (error) {
      _anchoredLine = null;
      _error = UserMessage('Playback problem', 'Could not seek.\n$error');
      _notify();
    }
  }

  String? _lyricsTagValue(Map<String, String> tags) {
    for (final entry in tags.entries) {
      if (entry.key.toUpperCase() == 'LYRICS') return entry.value;
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    player.dispose();
    positionListenable.dispose();
    super.dispose();
  }

  Future<void> _startFromBeginning(int serial) async {
    _handledCompletion = false;
    await player.seek(Duration.zero);
    if (serial != _playSerial || _disposed) return;
    _setPosition(Duration.zero);
    await player.play();
  }

  Future<Duration> _openMedia(String path) async {
    _handledCompletion = false;
    await player.open(Media(path), play: false);
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (player.state.duration == Duration.zero &&
        DateTime.now().isBefore(deadline)) {
      if (_disposed) return Duration.zero;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return player.state.duration;
  }

  void _onPosition(Duration value) {
    // The Windows backend can jump the clock back to zero when a track
    // finishes. Ignore that rewind so the highlight does not flash to the
    // first line before the completed event is handled. A real seek still
    // goes through [seekTo], which sets the position itself.
    final finishedRewind =
        duration > Duration.zero &&
        _maxPosition > const Duration(seconds: 1) &&
        _maxPosition + const Duration(milliseconds: 1500) >= duration &&
        value < const Duration(milliseconds: 400);
    if (finishedRewind) return;
    // A seek usually lands a little before the requested time. Until the
    // clock catches the clicked line, keep that line instead of the one above.
    final anchor = _anchoredLine;
    if (anchor != null &&
        anchor >= 0 &&
        anchor < lines.length &&
        lines[anchor].timestamp != null &&
        value < lines[anchor].timestamp!) {
      _setPosition(value);
      return;
    }
    _anchoredLine = null;
    _setPosition(value);
    _updateActiveLine();
  }

  void _onDuration(Duration value) {
    if (value == duration) return;
    duration = value;
    _notify();
  }

  void _onPlaying(bool value) {
    if (playing == value) return;
    playing = value;
    _notify();
  }

  void _onCompleted(bool ended) {
    if (!ended || _handledCompletion) return;
    if (mode == PlayMode.idle || !_playbackReachedEnd()) return;
    _handledCompletion = true;
    final end = duration > Duration.zero ? duration : position;
    _holdAtEnd = true;
    if (positionListenable.value != end) {
      positionListenable.value = end;
    }
    activeIndex = lineIndexAt(lines, end);
    _maxPosition = Duration.zero;
    if (mode == PlayMode.learning) {
      unawaited(_writeOnComplete());
    } else if (mode == PlayMode.verifying) {
      statusMessage = 'Playback finished.';
    }
    _notify();
  }

  void _onPlayerError(String message) {
    if (_suppressErrors ||
        _disposed ||
        message.toLowerCase().contains('.lrc')) {
      return;
    }
    _error = UserMessage('Playback problem', message);
    _notify();
  }

  /// True once playback has actually reached the end of this pass.
  ///
  /// A completed event also arrives if the player is restarted, and that one
  /// must not overwrite the .lrc file.
  bool _playbackReachedEnd() {
    final total = duration;
    if (_maxPosition < const Duration(milliseconds: 500)) return false;
    if (total <= Duration.zero) {
      return _maxPosition > const Duration(seconds: 2);
    }
    final tolerance = total < const Duration(seconds: 5)
        ? const Duration(milliseconds: 400)
        : const Duration(milliseconds: 1500);
    return _maxPosition + tolerance >= total;
  }

  void _setPosition(Duration value) {
    if (_holdAtEnd &&
        duration > Duration.zero &&
        value + const Duration(milliseconds: 400) < duration) {
      return;
    }
    if (value > _maxPosition) _maxPosition = value;
    if (positionListenable.value != value) {
      positionListenable.value = value;
    }
  }

  void _updateActiveLine() {
    if (mode == PlayMode.learning) return;
    final next = lineIndexAt(lines, position);
    if (next == activeIndex) return;
    activeIndex = next;
    _notify();
  }

  void _enqueueLrcSave() {
    _saveTail = _saveTail.then((_) => _saveEditsNow());
  }

  Future<void> _saveEditsNow() async {
    final path = lrcPath;
    if (path == null || _disposed) return;
    try {
      final contents = encodeLrc(title, lines);
      if (_disposed) return;
      await File(path).writeAsString(contents, flush: true);
    } catch (error) {
      if (_disposed) return;
      _error = UserMessage(
        'Could not write lyrics',
        'The .lrc file was not saved.\n$error',
      );
      _notify();
    }
  }

  Future<void> _writeOnComplete() async {
    if (_disposed || _writing || mode != PlayMode.learning) return;
    final path = lrcPath;
    if (path == null) return;
    _writing = true;
    try {
      final marked = lines
          .where((line) => line.timestamp != null && !line.isBlank)
          .length;
      await File(path).writeAsString(encodeLrc(title, lines), flush: true);
      if (_disposed) return;
      mode = PlayMode.idle;
      final name = p.basename(path);
      statusMessage = marked == 0
          ? 'Wrote $name, but no lines were marked.'
          : 'Wrote $name.';
      _notice = 'Saved $path';
      _notify();
    } catch (error) {
      if (_disposed) return;
      _error = UserMessage(
        'Could not write lyrics',
        'The .lrc file was not saved.\n$error',
      );
      _notify();
    } finally {
      _writing = false;
    }
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }
}
