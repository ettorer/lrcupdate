import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'app_theme.dart';
import 'lrc_codec.dart';
import 'lyrics_controller.dart';

class LyricsPage extends StatefulWidget {
  const LyricsPage({super.key});

  @override
  State<LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<LyricsPage> {
  final LyricsController controller = LyricsController();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _offsetController = TextEditingController();
  final List<GlobalKey> _rowKeys = [];

  int _generation = 0;
  int _scrollToken = 0;
  int? _lastFollow;
  double? _dragMilliseconds;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    controller.addListener(_onController);
  }

  @override
  void dispose() {
    controller.removeListener(_onController);
    controller.dispose();
    _scrollController.dispose();
    _offsetController.dispose();
    super.dispose();
  }

  void _onController() {
    if (!mounted) return;
    final error = controller.consumeError();
    final notice = controller.consumeNotice();

    var scrollToTop = false;
    if (controller.generation != _generation) {
      _generation = controller.generation;
      _rowKeys
        ..clear()
        ..addAll(List.generate(controller.lines.length, (_) => GlobalKey()));
      _lastFollow = null;
      scrollToTop = true;
    }
    if (controller.scrollToken != _scrollToken) {
      _scrollToken = controller.scrollToken;
      _lastFollow = null;
      scrollToTop = true;
    }
    if (scrollToTop) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        _scrollController.jumpTo(0);
      });
    }

    final follow = controller.highlightIndex;
    if (follow != null && follow != _lastFollow && follow < _rowKeys.length) {
      final learning = controller.mode == PlayMode.learning;
      _lastFollow = follow;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (learning) {
          _scrollLearnByOneLine(follow);
        } else {
          _reveal(follow);
        }
      });
    }

    setState(() {});
    if (error == null && notice == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (error != null) {
        _showMessage(error);
      } else if (notice != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(notice)));
      }
    });
  }

  void _reveal(int index) {
    if (!mounted || index < 0 || index >= _rowKeys.length) return;
    final target = _rowKeys[index].currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      alignment: 0.33,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  /// Moves the lyric that was just marked up by one row, when the list overflows.
  ///
  /// The first three lyric lines stay where they are. Scrolling starts on the
  /// fourth line, so the opening lines do not slide off the top.
  void _scrollLearnByOneLine(int index) {
    if (_lyricOrdinal(index) < 4) return;
    if (!mounted || !_scrollController.hasClients) return;
    final scroll = _scrollController.position;
    if (scroll.maxScrollExtent <= 0) return;

    final current = _rowKeys[index].currentContext?.findRenderObject();
    if (current is! RenderBox || !current.hasSize) return;

    var delta = current.size.height;
    final nextIndex = _nextLyricIndex(index);
    if (nextIndex != null) {
      final next = _rowKeys[nextIndex].currentContext?.findRenderObject();
      if (next is RenderBox && next.hasSize) {
        final gap =
            next.localToGlobal(Offset.zero).dy -
            current.localToGlobal(Offset.zero).dy;
        if (gap > 0) delta = gap;
      }
    }

    final target = (scroll.pixels + delta).clamp(0.0, scroll.maxScrollExtent);
    if ((target - scroll.pixels).abs() < 1) return;
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  /// 1-based position of [index] among lyric rows, skipping blank spacers.
  int _lyricOrdinal(int index) {
    var count = 0;
    final last = index < controller.lines.length
        ? index
        : controller.lines.length - 1;
    for (var i = 0; i <= last; i++) {
      if (!controller.lines[i].isBlank) count++;
    }
    return count;
  }

  int? _nextLyricIndex(int index) {
    for (var next = index + 1; next < controller.lines.length; next++) {
      if (!controller.lines[next].isBlank) return next;
    }
    return null;
  }

  Future<void> _open() async {
    if (_picking || controller.busy) return;
    setState(() => _picking = true);
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: 'Open MP3',
        type: FileType.custom,
        allowedExtensions: const ['mp3'],
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      );
      if (!mounted || picked == null) return;
      final path = picked.path;
      if (path == null || !path.toLowerCase().endsWith('.mp3')) {
        await _showMessage(
          const UserMessage('Cannot open', 'Choose an MP3 file.'),
        );
        return;
      }
      final failure = await controller.openMp3(path);
      if (!mounted || failure == null) return;
      await _showMessage(failure);
    } catch (error) {
      if (!mounted) return;
      await _showMessage(
        UserMessage('Cannot open', 'Could not show the file dialog.\n$error'),
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _learn() async {
    if (!controller.hasTrack || controller.busy) return;
    final exists = await controller.lrcFileExists();
    if (!mounted) return;
    if (exists) {
      final name = p.basename(controller.lrcPath!);
      final overwrite = await _confirm(
        title: 'Overwrite lyrics file?',
        body:
            '$name already exists in this folder.\n\n'
            'Learn replaces it when the track finishes.',
        confirmLabel: 'Overwrite',
      );
      if (!overwrite || !mounted) return;
    } else if (controller.timedCount > 0) {
      final restart = await _confirm(
        title: 'Start Learn over?',
        body: 'This clears the timings marked so far.',
        confirmLabel: 'Start over',
      );
      if (!restart || !mounted) return;
    }
    await controller.beginLearn();
  }

  Future<void> _exportEmbeddedLyrics() async {
    if (!controller.hasTrack || controller.busy) return;
    final exists = await controller.lrcFileExists();
    if (!mounted) return;
    if (exists) {
      final name = p.basename(controller.lrcPath!);
      final overwrite = await _confirm(
        title: 'Overwrite lyrics file?',
        body:
            '$name already exists in this folder.\n\n'
            'Exporting the MP3 LYRICS tag will replace it.',
        confirmLabel: 'Overwrite',
      );
      if (!overwrite || !mounted) return;
    }
    await controller.exportEmbeddedLyrics(overwrite: exists);
  }

  Future<void> _applyOffset() async {
    final value = int.tryParse(_offsetController.text.trim());
    if (value == null) {
      await _showMessage(
        const UserMessage(
          'Invalid offset',
          'Enter a whole number of centiseconds. For example, 50 means 0.50 seconds. Use a leading minus sign for a negative offset.',
        ),
      );
      return;
    }
    FocusScope.of(context).unfocus();
    controller.applyTimestampOffset(value);
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(confirmLabel),
            ),
          ],
        );
      },
    );
    return result ?? false;
  }

  Future<void> _showMessage(UserMessage message) {
    return showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(message.title),
          content: Text(message.body),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = _picking || controller.busy;
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lyrics_outlined, size: 22),
            SizedBox(width: 10),
            Text('Synced Lyrics'),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
            child: FilledButton.icon(
              onPressed: busy ? null : _open,
              icon: const Icon(Icons.folder_open, size: 18),
              label: const Text('Open MP3'),
            ),
          ),
        ],
      ),
      body: controller.hasTrack ? _workbench() : _emptyState(busy),
    );
  }

  Widget _emptyState(bool busy) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.lyrics_outlined,
                size: 52,
                color: AppColors.amber,
              ),
              const SizedBox(height: 18),
              const Text(
                'Open an MP3. A matching .lrc file is used first, followed by a matching .txt file or the MP3 LYRICS tag.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              const Text(
                'Learn plays the song. Click a line when the singer starts it, '
                'and the app writes an .lrc file when the track ends.\n\n'
                'Verify plays an existing .lrc file, highlights the current line, '
                'and lets you edit a time by clicking it.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.muted, height: 1.45),
              ),
              const SizedBox(height: 22),
              FilledButton.icon(
                onPressed: busy ? null : _open,
                icon: const Icon(Icons.folder_open, size: 18),
                label: const Text('Open MP3'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _workbench() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: Column(
            children: [
              _transport(),
              const SizedBox(height: 8),
              Expanded(child: _lyrics()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _transport() {
    final canControl = !controller.busy;
    final canResume =
        canControl &&
        !controller.playing &&
        !controller.completed &&
        controller.position > Duration.zero;
    final canPause = canControl && controller.playing;
    final accent = controller.mode == PlayMode.learning
        ? AppColors.amber
        : controller.mode == PlayMode.verifying
        ? AppColors.blue
        : AppColors.green;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  controller.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (controller.mode != PlayMode.idle) ...[
                const SizedBox(width: 12),
                _modeChip(accent),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Tooltip(
            message: controller.mp3Path ?? '',
            child: Text(
              controller.mp3Path ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            [
              if (controller.lyricsFileName != null) controller.lyricsFileName!,
              if (controller.lrcFileName != null) controller.lrcFileName!,
              '${controller.lyricCount} lines',
              '${controller.timedCount} timed',
            ].join('   ·   '),
            style: const TextStyle(color: AppColors.muted, fontSize: 13),
          ),
          const SizedBox(height: 6),
          _slider(),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Tooltip(
                message: 'Play from the start and record a time for each line you click',
                child: FilledButton.icon(
                  onPressed: canControl ? _learn : null,
                  icon: const Icon(Icons.fiber_manual_record, size: 16),
                  label: const Text('Learn'),
                ),
              ),
              Tooltip(
                message: controller.canVerify
                    ? 'Play from the start and highlight each line on its time'
                    : 'Verify is available when timings come from an .lrc file',
                child: FilledButton.icon(
                  onPressed: canControl && controller.canVerify
                      ? controller.beginVerify
                      : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.blue,
                    foregroundColor: const Color(0xFF101114),
                    disabledBackgroundColor: AppColors.blue.withValues(
                      alpha: 0.35,
                    ),
                    disabledForegroundColor: const Color(0xFF101114),
                  ),
                  icon: const Icon(Icons.play_arrow, size: 20),
                  label: const Text('Verify'),
                ),
              ),
              Tooltip(
                message: controller.playing ? 'Pause' : 'Resume',
                child: OutlinedButton.icon(
                  onPressed: (canPause || canResume)
                      ? controller.togglePlayPause
                      : null,
                  icon: Icon(
                    controller.playing ? Icons.pause : Icons.play_arrow,
                    size: 18,
                  ),
                  label: Text(controller.playing ? 'Pause' : 'Resume'),
                ),
              ),
              Tooltip(
                message: 'Stop and return to the start',
                child: OutlinedButton.icon(
                  onPressed:
                      canControl &&
                          (controller.playing ||
                              controller.mode != PlayMode.idle ||
                              controller.position > Duration.zero)
                      ? controller.stop
                      : null,
                  icon: const Icon(Icons.stop, size: 18),
                  label: const Text('Stop'),
                ),
              ),
              SizedBox(
                width: 280,
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _offsetController,
                        keyboardType: const TextInputType.numberWithOptions(
                          signed: true,
                        ),
                        textAlign: TextAlign.center,
                        decoration: const InputDecoration(
                          hintText: 'Centiseconds',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                        ),
                        onSubmitted: (_) => _applyOffset(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Tooltip(
                      message: 'Apply this offset to every timed line; -50 means minus 0.50 seconds.',
                      child: OutlinedButton(
                        onPressed: canControl ? _applyOffset : null,
                        child: const Text('Apply offset'),
                      ),
                    ),
                  ],
                ),
              ),
              Tooltip(
                message: 'Store the current LRC content in the MP3 ID3 custom tag named LYRICS.',
                child: OutlinedButton.icon(
                  onPressed: canControl && controller.timedCount > 0
                      ? controller.embedLyrics
                      : null,
                  icon: const Icon(Icons.lyrics_outlined, size: 18),
                  label: const Text('Embed LRC'),
                ),
              ),
              Tooltip(
                message: 'Read the MP3 ID3 custom tag named LYRICS and write it to the matching .lrc file.',
                child: OutlinedButton.icon(
                  onPressed: canControl ? _exportEmbeddedLyrics : null,
                  icon: const Icon(Icons.file_download_outlined, size: 18),
                  label: const Text('Export LYRICS'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border(left: BorderSide(color: accent, width: 3)),
            ),
            child: Text(
              controller.statusMessage,
              style: const TextStyle(height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeChip(Color accent) {
    final label = controller.mode == PlayMode.learning
        ? 'LEARNING'
        : 'VERIFYING';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _slider() {
    return ValueListenableBuilder<Duration>(
      valueListenable: controller.positionListenable,
      builder: (context, position, _) {
        final total = controller.duration;
        final maxMilliseconds = total.inMilliseconds;
        final safeMax = maxMilliseconds <= 0 ? 1.0 : maxMilliseconds.toDouble();
        final raw = _dragMilliseconds ?? position.inMilliseconds.toDouble();
        final value = raw.clamp(0.0, safeMax);
        return Row(
          children: [
            _clock(Duration(milliseconds: value.round()), alignEnd: false),
            Expanded(
              child: Slider(
                min: 0,
                max: safeMax,
                value: value,
                onChanged: maxMilliseconds <= 0
                    ? null
                    : (next) => setState(() => _dragMilliseconds = next),
                onChangeEnd: (next) async {
                  setState(() => _dragMilliseconds = null);
                  try {
                    await controller.seekTo(
                      Duration(milliseconds: next.round()),
                    );
                  } catch (error) {
                    if (!mounted) return;
                    await _showMessage(
                      UserMessage(
                        'Playback problem',
                        'Could not seek.\n$error',
                      ),
                    );
                  }
                },
              ),
            ),
            _clock(total, alignEnd: true),
          ],
        );
      },
    );
  }

  Widget _clock(Duration duration, {required bool alignEnd}) {
    return SizedBox(
      width: 84,
      child: Text(
        formatClock(duration),
        textAlign: alignEnd ? TextAlign.right : TextAlign.left,
        style: const TextStyle(
          fontFamily: 'Consolas',
          fontSize: 13,
          color: AppColors.text,
        ),
      ),
    );
  }

  Widget _lyrics() {
    if (controller.lyricCount == 0) {
      return const Center(
        child: Text(
          'This text file has no lyric lines.',
          style: TextStyle(color: AppColors.muted),
        ),
      );
    }

    if (_rowKeys.length != controller.lines.length) {
      _rowKeys
        ..clear()
        ..addAll(List.generate(controller.lines.length, (_) => GlobalKey()));
    }

    final highlight = controller.highlightIndex;
    return Scrollbar(
      controller: _scrollController,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.only(right: 14, bottom: 24),
        child: Column(
          children: [
            for (var index = 0; index < controller.lines.length; index++)
              if (controller.lines[index].isBlank)
                const SizedBox(height: 14)
              else
                LyricRow(
                  key: _rowKeys[index],
                  text: controller.lines[index].text,
                  timestamp: controller.lines[index].timestamp,
                  highlighted: highlight == index,
                  passed:
                      controller.mode != PlayMode.learning &&
                      highlight != null &&
                      index < highlight,
                  timeEditable:
                      controller.mode != PlayMode.learning &&
                      controller.canVerify,
                  onTimeCommit: (time) =>
                      controller.updateTimestamp(index, time),
                  onTap:
                      controller.mode == PlayMode.learning ||
                          controller.lines[index].timestamp != null
                      ? () => controller.onLineTap(index)
                      : null,
                ),
          ],
        ),
      ),
    );
  }
}

class LyricRow extends StatelessWidget {
  const LyricRow({
    super.key,
    required this.text,
    required this.timestamp,
    required this.highlighted,
    required this.passed,
    required this.timeEditable,
    required this.onTimeCommit,
    required this.onTap,
  });

  final String text;
  final Duration? timestamp;
  final bool highlighted;
  final bool passed;
  final bool timeEditable;
  final ValueChanged<Duration> onTimeCommit;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final timeColor = timestamp == null
        ? AppColors.muted.withValues(alpha: 0.65)
        : passed
        ? AppColors.muted
        : AppColors.amber;
    final textColor = passed ? AppColors.muted : AppColors.text;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: highlighted
              ? AppColors.amber.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: highlighted ? AppColors.amber : Colors.transparent,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _TimestampCell(
                timestamp: timestamp,
                color: timeColor,
                editable: timeEditable,
                onCommit: onTimeCommit,
                onPlainTap: onTap,
              ),
              Expanded(
                child: InkWell(
                  borderRadius: const BorderRadius.horizontal(
                    right: Radius.circular(8),
                  ),
                  onTap: onTap,
                  hoverColor: Colors.white.withValues(alpha: 0.04),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(0, 9, 12, 9),
                    child: AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 180),
                      style: TextStyle(
                        fontFamily: 'Segoe UI',
                        fontSize: 16,
                        height: 1.35,
                        fontWeight: highlighted
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: textColor,
                      ),
                      child: Text(text),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TimestampCell extends StatefulWidget {
  const _TimestampCell({
    required this.timestamp,
    required this.color,
    required this.editable,
    required this.onCommit,
    required this.onPlainTap,
  });

  final Duration? timestamp;
  final Color color;
  final bool editable;
  final ValueChanged<Duration> onCommit;
  final VoidCallback? onPlainTap;

  @override
  State<_TimestampCell> createState() => _TimestampCellState();
}

class _TimestampCellState extends State<_TimestampCell> {
  final FocusNode _focus = FocusNode();
  final TextEditingController _text = TextEditingController();
  bool _hover = false;
  bool _editing = false;
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (_focus.hasFocus || !_editing) return;
    _finish(revertIfInvalid: true);
  }

  void _beginEdit() {
    if (!widget.editable) return;
    _text.text = widget.timestamp == null ? '' : formatClock(widget.timestamp!);
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _text.text.length,
    );
    setState(() {
      _editing = true;
      _invalid = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing) _focus.requestFocus();
    });
  }

  void _finish({required bool revertIfInvalid}) {
    if (!_editing) return;
    final parsed = parseClock(_text.text);
    if (parsed == null) {
      if (revertIfInvalid) {
        setState(() {
          _editing = false;
          _invalid = false;
        });
        return;
      }
      setState(() => _invalid = true);
      return;
    }
    setState(() {
      _editing = false;
      _invalid = false;
    });
    widget.onCommit(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final borderColor = _invalid ? const Color(0xFFE07A7A) : AppColors.amber;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
      child: _editing
          ? SizedBox(
              width: 96,
              child: Focus(
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent ||
                      event.logicalKey != LogicalKeyboardKey.escape) {
                    return KeyEventResult.ignored;
                  }
                  setState(() {
                    _editing = false;
                    _invalid = false;
                  });
                  return KeyEventResult.handled;
                },
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 13,
                    color: AppColors.text,
                  ),
                  cursorColor: AppColors.amber,
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    filled: true,
                    fillColor: AppColors.background,
                    border: _timeBorder(borderColor),
                    enabledBorder: _timeBorder(borderColor),
                    focusedBorder: _timeBorder(borderColor),
                  ),
                  onSubmitted: (_) => _finish(revertIfInvalid: false),
                ),
              ),
            )
          : MouseRegion(
              cursor: widget.editable || widget.onPlainTap != null
                  ? SystemMouseCursors.click
                  : MouseCursor.defer,
              onEnter: (_) => setState(() => _hover = true),
              onExit: (_) => setState(() => _hover = false),
              child: GestureDetector(
                onTap: widget.editable ? _beginEdit : widget.onPlainTap,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: 84,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: widget.editable && _hover
                        ? AppColors.amber.withValues(alpha: 0.28)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: widget.editable && _hover
                          ? AppColors.amber
                          : Colors.transparent,
                    ),
                  ),
                  child: Text(
                    widget.timestamp == null
                        ? '—'
                        : formatClock(widget.timestamp!),
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 13,
                      color: widget.color,
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  OutlineInputBorder _timeBorder(Color color) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(4),
      borderSide: BorderSide(color: color),
    );
  }
}
