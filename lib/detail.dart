import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'ai/offline_models.dart';
import 'export_preview.dart';
import 'markdown_reader.dart';
import 'minute_editor.dart';
import 'models.dart';
import 'revision.dart';
import 'store.dart';
import 'platforms/bridge.dart' as bridge;
import 'ui/split_view.dart';
import 'ui/offline_models.dart';
import 'ui/usage_details.dart';

String _stamp(int ms) => durationLabel(ms);

Color _teal(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xff68dec8)
    : const Color(0xff006d5d);

/// Commands cross the native channel serially. Ignore a stale position reply
/// after a seek, otherwise the scrubber briefly jumps to the previous time.
class _Audio extends ChangeNotifier {
  _Audio(this.dir, this.end, this.onError);
  static const _channel = bridge.audio;
  final String dir;
  final int end;
  final void Function(String) onError;
  int ms = 0;
  double speed = 1;
  bool playing = false;
  bool _closed = false;
  bool _pending = false;
  Timer? _timer;
  int _generation = 0;

  Future<void> _command(Future<void> Function() run) async {
    if (_closed || _pending || end <= 0) return;
    _pending = true;
    _generation++;
    _timer?.cancel();
    try {
      await run();
      if (!_closed && playing) _poll(_generation);
    } catch (e) {
      playing = false;
      if (!_closed) {
        onError(
          e is PlatformException && e.message != null
              ? e.message!
              : '暂时无法播放，请检查本机录音文件',
        );
      }
    } finally {
      _pending = false;
      if (!_closed) notifyListeners();
    }
  }

  void _poll(int generation) {
    _timer = Timer(const Duration(milliseconds: 220), () async {
      try {
        final pos = await _channel.invokeMapMethod<String, dynamic>('position');
        if (_closed || _generation != generation) return;
        ms = ((pos?['ms'] as int?) ?? ms).clamp(0, end);
        playing = pos?['playing'] == true;
        if (pos?['error'] is String && (pos!['error'] as String).isNotEmpty) {
          onError(pos['error'] as String);
        }
        if (playing) _poll(generation);
      } catch (_) {
        if (_closed || _generation != generation) return;
        playing = false;
        onError('播放中断，请重新播放');
      }
      notifyListeners();
    });
  }

  Future<void> _play(int start) async {
    ms = start.clamp(0, end - 1);
    await _channel.invokeMethod<void>('play', {
      'dir': dir,
      'ms': ms,
      'speed': speed,
    });
    playing = true;
  }

  Future<void> listenAt(int start) => _command(() => _play(start));
  Future<void> seek(int start) => _command(() async {
    ms = start.clamp(0, end);
    if (playing) {
      if (ms >= end) {
        await _channel.invokeMethod<void>('stopPlayer');
        playing = false;
      } else {
        await _play(ms);
      }
    }
  });
  Future<void> setSpeed(double value) => _command(() async {
    speed = value;
    if (playing) await _play(ms);
  });
  Future<void> pause() => _command(() async {
    if (!playing) return;
    await _channel.invokeMethod<void>('pausePlayer');
    playing = false;
  });
  Future<void> toggle() => playing ? pause() : listenAt(ms >= end ? 0 : ms);
  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    unawaited(_channel.invokeMethod<void>('stopPlayer').catchError((_) {}));
    super.dispose();
  }
}

class _PlayerBar extends StatefulWidget {
  const _PlayerBar(this.audio, this.marks, this.onMark, this.onShowMarks);
  final _Audio audio;
  final List<int> marks;
  final VoidCallback onMark;
  final VoidCallback onShowMarks;

  @override
  State<_PlayerBar> createState() => _PlayerBarState();
}

class _PlayerBarState extends State<_PlayerBar> {
  double? _drag;
  static double _volume = 1;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final audio = widget.audio;
    return Material(
      color: cs.surface,
      child: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: audio,
          builder: (context, _) {
            final ms = _drag?.round() ?? audio.ms;
            final small = TextStyle(
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: cs.onSurfaceVariant,
            );
            final timeline = Row(
              children: [
                Text(_stamp(ms), style: small),
                Expanded(
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Slider(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 14,
                        ),
                        value: ms.toDouble(),
                        max: audio.end > 0 ? audio.end.toDouble() : 1.0,
                        activeColor: _teal(context),
                        inactiveColor: cs.outlineVariant,
                        onChanged: (v) => setState(() => _drag = v),
                        onChangeEnd: (v) {
                          unawaited(audio.seek(v.round()));
                          setState(() => _drag = null);
                        },
                      ),
                      if (widget.marks.isNotEmpty && audio.end > 0)
                        Positioned.fill(
                          left: 14,
                          right: 14,
                          child: IgnorePointer(
                            child: Stack(
                              children: [
                                for (final mark in widget.marks)
                                  Align(
                                    alignment: Alignment(
                                      (mark / audio.end).clamp(0, 1) * 2 - 1,
                                      0,
                                    ),
                                    child: Container(
                                      width: 3,
                                      height: 10,
                                      decoration: BoxDecoration(
                                        color: const Color(0xffe6a340),
                                        borderRadius: BorderRadius.circular(2),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Text(_stamp(audio.end), style: small),
              ],
            );
            final controls = Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                PopupMenuButton<double>(
                  tooltip: '播放速度',
                  initialValue: audio.speed,
                  onSelected: audio.setSpeed,
                  itemBuilder: (_) => [
                    for (final speed in const [0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
                      PopupMenuItem(value: speed, child: Text('$speed 倍速')),
                  ],
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: Center(
                      child: Text(
                        '${audio.speed}×',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '后退 10 秒',
                  onPressed: () => audio.seek(ms - 10000),
                  icon: const Icon(Icons.replay_10_rounded),
                ),
                IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: cs.onSurface,
                    foregroundColor: cs.surface,
                    minimumSize: const Size.square(50),
                  ),
                  tooltip: audio.playing ? '暂停' : '播放',
                  onPressed: audio.toggle,
                  icon: Icon(
                    audio.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: 30,
                  ),
                ),
                IconButton(
                  tooltip: '快进 10 秒',
                  onPressed: () => audio.seek(ms + 10000),
                  icon: const Icon(Icons.forward_10_rounded),
                ),
                IconButton(
                  tooltip: '轻触添加标记，长按查看',
                  onLongPress: widget.onShowMarks,
                  onPressed: widget.onMark,
                  icon: Badge.count(
                    count: widget.marks.length,
                    isLabelVisible: widget.marks.isNotEmpty,
                    backgroundColor: _teal(context),
                    textColor: cs.surface,
                    child: const Icon(Icons.bookmark_add_outlined),
                  ),
                ),
              ],
            );
            return LayoutBuilder(
              builder: (context, size) {
                final wide = size.maxWidth >= 720;
                return Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: wide ? 20 : 16,
                    vertical: wide ? 12 : 6,
                  ),
                  child: wide
                      ? SizedBox(
                          height: 56,
                          child: Row(
                            children: [
                              SizedBox(width: 290, child: controls),
                              const SizedBox(width: 18),
                              Expanded(child: timeline),
                              if (bridge.isBrowser) ...[
                                const SizedBox(width: 20),
                                Icon(
                                  _volume == 0
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                  size: 20,
                                ),
                                SizedBox(
                                  width: 108,
                                  child: Slider(
                                    value: _volume,
                                    semanticFormatterCallback: (v) =>
                                        '音量 ${(v * 100).round()}%',
                                    onChanged: (v) {
                                      setState(() => _volume = v);
                                      unawaited(
                                        bridge.audio.invokeMethod<void>(
                                          'volume',
                                          {'volume': v},
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ],
                          ),
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [timeline, controls],
                        ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class DetailPage extends StatefulWidget {
  const DetailPage(
    this.meeting, {
    super.key,
    this.processOnOpen = false,
    this.embedded = false,
    this.onClose,
  });
  final bool embedded;
  final VoidCallback? onClose;
  final bool processOnOpen;
  final Meeting meeting;

  @override
  State<DetailPage> createState() => _DetailState();
}

class _DetailState extends State<DetailPage> with WidgetsBindingObserver {
  Meeting get m => widget.meeting;
  late final _Audio audio;
  final _transcriptKey = GlobalKey<_TranscriptState>();
  final _tabs = GlobalKey();
  bool _sideBySide = false;
  // Selecting a document only changes this view. A newly confirmed job can
  // choose a different mode in its cost dialog, including automatic jobs.
  MinuteMode? _selection;
  MinuteMode get _mode => _selection ?? store.modeFor(m);
  bool _wasProcessing = false;
  bool _source = false;
  OfflineGrant? _offlineGrant;
  bool _askingOffline = false;
  int _visibility = 0;

  void _followJob() {
    if (_offlineGrant?.matches(store, m) == false) _offlineGrant = null;
    if (_processing && !_wasProcessing) _selection = null;
    _wasProcessing = _processing;
  }

  Future<void> _modelChanged() async {
    final grant = _offlineGrant;
    if (grant == null || !mounted) return;
    if (offlineModels.active || offlineModels.state == ModelState.inspecting) {
      return;
    }
    if (offlineModels.ready) {
      final closed = modelProgressClosedFor(context);
      if (closed != null) {
        await closed;
        // Hiding the app, changing meetings or cancelling invalidates the grant
        // even if the progress sheet is still on screen.
        if (!mounted || !identical(_offlineGrant, grant)) return;
      }
    }
    setState(() => _offlineGrant = null);
    if (!offlineModels.ready) return;
    unawaited(
      store.process(context, m, mode: _mode, offline: true, grant: grant),
    );
  }

  Future<void> _requestOffline() async {
    if (_askingOffline || _offlineGrant != null) return;
    if (offlineModels.ready) {
      await store.process(context, m, mode: _mode, offline: true);
      return;
    }
    _askingOffline = true;
    final visibility = _visibility;
    final meeting = m;
    final grant = OfflineGrant(
      meeting,
      offlineModels.generation + (offlineModels.canStart ? 1 : 0),
    );
    try {
      final accepted = await confirm(
        context,
        '下载模型并离线转写？',
        '${offlineModels.sizes}。默认仅用 Wi-Fi，已有下载会继续。\n\n'
            '模型就绪后，若仍在此会议，将自动在本机转写这段录音并区分发言人。'
            '无需密钥，不上传录音，准确率可能低于在线转写。请保持应用在前台。'
            '离开后请返回手动开始。生成纪要需另行确认发送文字。',
        '下载并转写',
      );
      if (!accepted ||
          !mounted ||
          visibility != _visibility ||
          !grant.matches(store, m) ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      setState(() => _offlineGrant = grant);
      if (offlineModels.canStart) {
        await offlineModels.start();
      } else {
        await _modelChanged();
      }
    } finally {
      _askingOffline = false;
    }
  }

  Widget _offlineAction() => ListenableBuilder(
    listenable: offlineModels,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (offlineModels.active || offlineModels.state == ModelState.failed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: modelProgress(context),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => showModelProgress(context),
          ),
        if (_offlineGrant != null)
          TextButton(
            onPressed: () => setState(() => _offlineGrant = null),
            child: const Text('取消自动开始，继续下载'),
          )
        else
          OutlinedButton.icon(
            onPressed: offlineModels.state == ModelState.inspecting
                ? null
                : _requestOffline,
            icon: const Icon(Icons.offline_bolt_outlined, size: 19),
            label: Text(
              offlineModels.ready
                  ? '离线转写 · 无需密钥'
                  : offlineModels.active
                  ? '就绪后离线转写'
                  : '下载并转写 · 本机免费',
            ),
          ),
      ],
    ),
  );

  // A failure or pause belongs to the selected generation job. When the
  // other document is opened its actions must not accidentally start a retry.
  bool get _resumeDocument =>
      m.transcriptionComplete &&
      !_processing &&
      (_mode == MinuteMode.markdown
          ? m.checkpoint['markdownJob'] != null
          : m.checkpoint['agents'] != null ||
                m.checkpoint['structuredJob'] != null);
  bool get _showStatus =>
      _resumeDocument ||
      (!_editable &&
          (_processing || !m.transcriptionComplete || _mode == m.minuteMode));

  void _listenAt(int ms) {
    unawaited(audio.listenAt(ms));
    if (_sideBySide) {
      final target = _tabs.currentContext;
      if (target != null) DefaultTabController.of(target).animateTo(0);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _transcriptKey.currentState?._refresh(locate: true),
      );
    }
  }

  bool _handleKey(KeyEvent event) {
    if (!mounted ||
        event is! KeyDownEvent ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed) {
      return false;
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus?.findAncestorWidgetOfExactType<EditableText>() != null ||
        focus?.findAncestorWidgetOfExactType<Slider>() != null) {
      return false;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.space:
        unawaited(audio.toggle());
      case LogicalKeyboardKey.arrowLeft:
        unawaited(audio.seek(audio.ms - 10000));
      case LogicalKeyboardKey.arrowRight:
        unawaited(audio.seek(audio.ms + 10000));
      default:
        return false;
    }
    return true;
  }

  bool _savingAction = false;
  bool get _processing => m.status == 'processing';
  bool get _editable => m.status == 'ready';
  bool get _canEditTurns =>
      m.transcriptionComplete &&
      m.segments.isNotEmpty &&
      m.status != 'recording' &&
      !m.pendingReview;
  bool get _paused => m.status == 'transcribed' || _resumeDocument;
  bool get _canEditMinutes =>
      !_processing && m.status != 'recording' && !m.pendingReview;
  bool _hasLabel(Segment s) =>
      s.speaker.isNotEmpty && s.speaker != 'unknown' && s.speaker != 'overlap';
  List<String> get _speakers =>
      m.segments.where(_hasLabel).map((s) => s.speaker).toSet().toList();
  List<Map> _entries(String section) =>
      (m.minutes[section] as List? ?? []).whereType<Map>().toList();
  String _from(String id) => m.display(id);

  @override
  void initState() {
    super.initState();
    audio = _Audio(m.dir, m.ms, _notify);
    if (supportsOfflineModels) offlineModels.addListener(_modelChanged);
    _followJob();
    store.addListener(_followJob);
    HardwareKeyboard.instance.addHandler(_handleKey);
    WidgetsBinding.instance.addObserver(this);
    // A model change or a duration limit can still require consent. Show the
    // dialog above this page rather than behind the newly pushed route.
    if (widget.processOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          unawaited(store.process(context, m, automatic: true));
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A notification permission sheet can transiently make the app inactive.
    // Once hidden, the grant is never restored, even if installation resumes.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _visibility++;
      if (_offlineGrant != null) setState(() => _offlineGrant = null);
    }
    if (state == AppLifecycleState.paused) unawaited(audio.pause());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_handleKey);
    store.removeListener(_followJob);
    if (supportsOfflineModels) offlineModels.removeListener(_modelChanged);
    audio.dispose();
    super.dispose();
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _save() async {
    if (!mounted) return;
    setState(() {});
    try {
      await store.save();
    } catch (_) {
      _notify('保存失败，请检查可用空间并重试');
    }
  }

  Future<bool> _confirm(
    String title,
    String note,
    String action, {
    bool destructive = false,
  }) async {
    return (await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: Text(note),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: destructive
                    ? FilledButton.styleFrom(
                        backgroundColor: Theme.of(ctx).colorScheme.error,
                      )
                    : null,
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
        )) ??
        false;
  }

  Future<String?> _edit(
    String title,
    String value, {
    String? helper,
    bool allowEmpty = false,
    bool multi = false,
    String? label,
    Widget Function(StateSetter update)? extra,
  }) {
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 24,
          ),
          title: Text(title),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (helper != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      helper,
                      style: Theme.of(ctx).textTheme.bodyMedium,
                    ),
                  ),
                TextFormField(
                  autofocus: true,
                  initialValue: value,
                  minLines: multi ? 3 : 1,
                  maxLines: multi ? 10 : 1,
                  maxLength: multi ? null : 60,
                  onChanged: (s) => update(() => value = s),
                  decoration: InputDecoration(
                    labelText: label,
                    border: const OutlineInputBorder(),
                  ),
                  onFieldSubmitted: (s) {
                    if (!multi && (allowEmpty || s.trim().isNotEmpty)) {
                      Navigator.pop(ctx, s.trim());
                    }
                  },
                ),
                if (extra != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: extra(update),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: allowEmpty || value.trim().isNotEmpty
                  ? () => Navigator.pop(ctx, value.trim())
                  : null,
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  Future<T?> _sheet<T>(
    String title,
    List<Widget> Function(BuildContext ctx) children,
  ) => showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 14),
            child: Text(
              title,
              style: Theme.of(ctx).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          ...children(ctx),
        ],
      ),
    ),
  );

  Future<void> _rename() async {
    final name = await _edit('会议名称', m.title);
    if (name == null || !mounted) return;
    m.title = name;
    await _save();
  }

  Future<void> _more(String action) async {
    switch (action) {
      case 'usage':
        await showUsageDetails(context, m);
      case 'rename':
        return _rename();
      case 'notes':
        final text = await _edit(
          '会议笔记',
          m.notes,
          multi: true,
          allowEmpty: true,
          helper: '笔记仅用于本地记录，重新生成纪要时仍会保留。',
        );
        if (text == null || !mounted) return;
        m.notes = text;
        await _save();
      case 'archive':
        m.archived = !m.archived;
        await _save();
      case 'marks':
        return _showMarks();
      case 'tags':
        final tags = await _edit(
          '标签',
          m.tags.join('，'),
          helper: '多个标签用逗号分隔',
          allowEmpty: true,
        );
        if (tags == null || !mounted) return;
        m.tags = tags
            .split(RegExp(r'[,，]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList();
        await _save();
      case 'regenerate':
        await store.process(context, m, mode: _mode, regenerate: true);
      case 'delete':
        if (await _confirm(
              '删除这场会议？',
              '录音、逐字稿、本场发言人姓名和纪要会一起删除，删除后无法恢复。',
              '删除',
              destructive: true,
            ) &&
            mounted) {
          await audio.pause();
          try {
            await store.delete(m);
            if (!mounted) return;
            if (widget.onClose case final close?) {
              close();
            } else {
              Navigator.pop(context);
            }
          } catch (_) {
            _notify('删除未成功，请稍后重试');
          }
        }
    }
  }

  Future<void> _editMinute(String section, {Map? entry}) async {
    if (audio.playing) await audio.pause();
    if (!mounted || !_canEditMinutes) return;
    await showMinuteEditor(context, m, section, entry: entry);
  }

  Future<void> _reviseMinutes() async {
    if (!mounted || !_canEditMinutes) return;
    await showRevisionChat(context, m, mode: _mode);
  }

  Future<void> _addEntry() async {
    final section = await _sheet<String>(
      '添加条目',
      (ctx) => [
        if (m.minutes['summary']?.toString().isNotEmpty != true)
          ListTile(
            leading: const Icon(Icons.notes_rounded),
            title: const Text('会议摘要'),
            onTap: () => Navigator.pop(ctx, 'summary'),
          ),
        for (final entry in minuteSections.entries)
          ListTile(
            leading: Icon(entry.value.$2),
            title: Text(entry.value.$1),
            onTap: () => Navigator.pop(ctx, entry.key),
          ),
      ],
    );
    if (section != null && mounted) await _editMinute(section);
  }

  Future<void> _toggleAction(Map row, bool checked) async {
    if (_savingAction || !_canEditMinutes) return;
    setState(() => _savingAction = true);
    try {
      await saveMinuteEntry(m, 'actions', row, {
        ...row.cast<String, dynamic>(),
        'done': checked,
      });
    } catch (_) {
      _notify('保存失败，请检查可用空间后重试');
    } finally {
      if (mounted) setState(() => _savingAction = false);
    }
  }

  void _mark() {
    final at = audio.ms;
    if (m.marks.any((time) => (time - at).abs() < 1000)) {
      unawaited(_showMarks());
      return;
    }
    m.marks.add(at);
    m.marks.sort();
    unawaited(_save());
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已标记 ${_stamp(at)}'),
          action: SnackBarAction(label: '查看标记', onPressed: _showMarks),
        ),
      );
  }

  Future<void> _showMarks() async {
    await _sheet<void>(
      '重点标记',
      (ctx) => [
        StatefulBuilder(
          builder: (ctx, update) => Column(
            children: [
              if (m.marks.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('在播放器右侧轻触书签，标记录音重点。'),
                ),
              for (final time in m.marks)
                ListTile(
                  leading: Icon(Icons.bookmark_rounded, color: _teal(ctx)),
                  title: Text(_stamp(time)),
                  subtitle: Text(
                    m.segments
                            .where((s) => s.start <= time && s.end > time)
                            .firstOrNull
                            ?.text ??
                        '点击回听',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: IconButton(
                    tooltip: '移除标记',
                    onPressed: () {
                      update(() => m.marks.remove(time));
                      unawaited(_save());
                    },
                    icon: const Icon(Icons.clear_rounded),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    audio.listenAt(time);
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => LayoutBuilder(
        builder: (context, size) {
          final cs = Theme.of(context).colorScheme;
          _sideBySide =
              size.maxWidth >= (widget.embedded ? 736 : 850) &&
              size.maxHeight >= 410;
          final date = m.created.toLocal();
          return DefaultTabController(
            length: _sideBySide ? 2 : 3,
            child: Scaffold(
              appBar: AppBar(
                automaticallyImplyLeading: !widget.embedded,
                leading: widget.embedded || widget.onClose == null
                    ? null
                    : BackButton(onPressed: widget.onClose),
                toolbarHeight: _sideBySide ? 76 : null,
                titleSpacing: widget.embedded ? 22 : 0,
                title: InkWell(
                  onTap: _rename,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        m.title,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: _sideBySide ? 23 : 17,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              '${date.month}月${date.day}日 ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            m.audioEncrypted
                                ? Icons.lock_outline_rounded
                                : Icons.lock_open_rounded,
                            size: 12,
                            color: m.audioEncrypted
                                ? cs.primary
                                : cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            m.audioEncrypted ? '已加密' : '未加密',
                            style: TextStyle(
                              fontSize: 12,
                              color: m.audioEncrypted
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                actions: [
                  if (_sideBySide && size.maxWidth >= 820)
                    IconButton(
                      tooltip: '用量与费用',
                      icon: const Icon(Icons.bar_chart_rounded),
                      onPressed: () => showUsageDetails(context, m),
                    ),
                  if (_sideBySide)
                    TextButton.icon(
                      icon: const Icon(Icons.edit_note_rounded),
                      label: const Text('笔记'),
                      onPressed: () => _more('notes'),
                    ),
                  IconButton(
                    tooltip: m.favorite ? '取消收藏' : '收藏',
                    icon: Icon(
                      m.favorite
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: m.favorite ? const Color(0xffe6a340) : null,
                    ),
                    onPressed: () {
                      m.favorite = !m.favorite;
                      _save();
                    },
                  ),
                  IconButton(
                    tooltip: '导出与分享',
                    onPressed:
                        (!_processing || m.transcriptionComplete) &&
                            (bridge.isBrowser ||
                                m.segments.isNotEmpty ||
                                m.minutes.isNotEmpty ||
                                m.markdown.isNotEmpty ||
                                m.notes.isNotEmpty)
                        ? () => showExportPreview(context, m, mode: _mode)
                        : null,
                    icon: const Icon(Icons.ios_share_rounded, size: 21),
                  ),
                  PopupMenuButton<String>(
                    tooltip: '更多操作',
                    onSelected: _more,
                    itemBuilder: (ctx) => [
                      const PopupMenuItem(value: 'usage', child: Text('用量与费用')),
                      const PopupMenuItem(value: 'rename', child: Text('重命名')),
                      const PopupMenuItem(value: 'tags', child: Text('编辑标签')),
                      const PopupMenuItem(value: 'notes', child: Text('会议笔记')),
                      if (!_processing)
                        PopupMenuItem(
                          value: 'archive',
                          child: Text(m.archived ? '移出存档' : '存档'),
                        ),
                      PopupMenuItem(
                        value: 'marks',
                        child: Text('重点标记（${m.marks.length}）'),
                      ),
                      if (_canEditMinutes && _canEditTurns)
                        const PopupMenuItem(
                          value: 'regenerate',
                          child: Text('重新生成纪要'),
                        ),
                      if (!_processing)
                        PopupMenuItem(
                          value: 'delete',
                          child: Text(
                            '删除会议',
                            style: TextStyle(color: cs.error),
                          ),
                        ),
                    ],
                  ),
                ],
                bottom: _sideBySide
                    ? null
                    : TabBar(
                        labelStyle: Theme.of(context).textTheme.labelLarge
                            ?.copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                        indicatorColor: _teal(context),
                        labelColor: _teal(context),
                        unselectedLabelColor: cs.onSurfaceVariant,
                        dividerColor: cs.outlineVariant,
                        tabs: const [
                          Tab(text: '纪要'),
                          Tab(text: '逐字稿'),
                          Tab(text: '发言人'),
                        ],
                      ),
              ),
              body: SafeArea(
                bottom: false,
                child: _sideBySide
                    ? SplitView(
                        label: '调整逐字稿和纪要宽度',
                        minLeft: 318,
                        minRight: 355,
                        left: Column(
                          children: [
                            TabBar(
                              key: _tabs,
                              tabs: const [
                                Tab(text: '会议逐字稿'),
                                Tab(text: '发言人'),
                              ],
                            ),
                            Expanded(
                              child: TabBarView(
                                children: [
                                  _Transcript(this, key: _transcriptKey),
                                  _participants(),
                                ],
                              ),
                            ),
                          ],
                        ),
                        right: Column(
                          children: [
                            _modeSwitch(),
                            const Divider(height: 1),
                            Expanded(child: _minutes()),
                          ],
                        ),
                      )
                    : Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 780),
                          child: TabBarView(
                            children: [
                              Column(
                                children: [
                                  _modeSwitch(),
                                  Expanded(child: _minutes()),
                                ],
                              ),
                              _Transcript(this),
                              _participants(),
                            ],
                          ),
                        ),
                      ),
              ),
              bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom > 0
                  ? null
                  : _PlayerBar(audio, m.marks, _mark, _showMarks),
            ),
          );
        },
      ),
    );
  }

  Widget _modeSwitch() {
    final cs = Theme.of(context).colorScheme;
    final buttons = Material(
      borderRadius: BorderRadius.circular(12),
      color: cs.onSurface.withValues(alpha: .055),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in MinuteMode.values)
              Flexible(
                child: Semantics(
                  selected: _mode == item,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      backgroundColor: _mode == item ? cs.surface : null,
                      foregroundColor: _mode == item
                          ? cs.primary
                          : cs.onSurfaceVariant,
                      textStyle: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(
                            fontSize: 13,
                            fontWeight: _mode == item
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                    ),
                    onPressed: () => setState(() => _selection = item),
                    child: Text(item.label, textAlign: TextAlign.center),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: _sideBySide
          ? Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      color: cs.primary,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    const Flexible(
                      child: Text(
                        'AI 会议纪要',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ],
                ),
                buttons,
              ],
            )
          : buttons,
    );
  }

  Widget _emptyDocument() {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          Icon(Icons.description_outlined, color: cs.primary, size: 30),
          const SizedBox(height: 10),
          Text(
            '尚未生成${_mode.label}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 6),
          Text(
            m.transcriptionComplete
                ? '沿用已有逐字稿，无需重新上传录音。两种纪要各自保存。'
                : '先转写录音，再按所选模式生成纪要。',
            style: TextStyle(color: cs.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
          if (_canEditMinutes) ...[
            const SizedBox(height: 14),
            FilledButton.icon(
              icon: const Icon(Icons.auto_awesome_outlined, size: 18),
              onPressed: () => store.process(context, m, mode: _mode),
              label: Text('生成${_mode.label}'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _staleNotice() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      children: [
        Text(
          '逐字稿或发言人已修改，请核对这份纪要。',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        if (_canEditMinutes && _canEditTurns)
          TextButton(
            onPressed: () => _more('regenerate'),
            child: const Text('重新生成'),
          ),
      ],
    ),
  );

  Widget _markdown() {
    final source = m.markdown;
    if (source.isEmpty) {
      return ListView(
        primary: false,
        padding: const EdgeInsets.all(16),
        children: [
          if (_showStatus) _status() else _emptyDocument(),
          if (_canEditMinutes)
            Center(
              child: TextButton.icon(
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('手动编写 Markdown'),
                onPressed: () => showMarkdownDocument(context, m, edit: true),
              ),
            ),
        ],
      );
    }
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_showStatus) _status(),
        if (m.markdownStale) _staleNotice(),
      ],
    );
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  icon: Icon(
                    _source ? Icons.visibility_outlined : Icons.code_rounded,
                    size: 18,
                  ),
                  label: Text(_source ? '预览' : '源码'),
                  onPressed: () => setState(() => _source = !_source),
                ),
                IconButton(
                  tooltip: '展开阅读',
                  onPressed: () => showMarkdownDocument(context, m),
                  icon: const Icon(Icons.open_in_full_rounded, size: 19),
                ),
                if (_canEditMinutes) ...[
                  IconButton(
                    tooltip: '编辑源码',
                    onPressed: () =>
                        showMarkdownDocument(context, m, edit: true),
                    icon: const Icon(Icons.edit_outlined, size: 19),
                  ),
                  TextButton.icon(
                    onPressed: _reviseMinutes,
                    icon: const Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 18,
                    ),
                    label: const Text('对话修订'),
                  ),
                ],
                PopupMenuButton<String>(
                  tooltip: 'Markdown 操作',
                  onSelected: (choice) {
                    switch (choice) {
                      case 'copy':
                      case 'plain':
                        copyMarkdown(context, source, plain: choice == 'plain');
                      case 'history':
                        showMarkdownHistory(context, m);
                      case 'regenerate':
                        _more('regenerate');
                      case 'export':
                        showExportPreview(context, m, mode: _mode);
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'copy',
                      child: Text('复制 Markdown 原文'),
                    ),
                    const PopupMenuItem(value: 'plain', child: Text('复制纯文本')),
                    PopupMenuItem(
                      value: 'history',
                      enabled:
                          _canEditMinutes && m.markdownRevisions.isNotEmpty,
                      child: const Text('历史版本'),
                    ),
                    if (_canEditMinutes && _canEditTurns)
                      const PopupMenuItem(
                        value: 'regenerate',
                        child: Text('重新生成'),
                      ),
                    if (!_processing || m.transcriptionComplete)
                      const PopupMenuItem(
                        value: 'export',
                        child: Text('导出与分享'),
                      ),
                  ],
                  icon: const Icon(Icons.more_horiz_rounded),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _source
                ? ListView(
                    key: PageStorageKey('markdown-source-${m.id}'),
                    primary: false,
                    padding: const EdgeInsets.all(20),
                    children: [
                      header,
                      SelectableText(
                        source,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontFamilyFallback: ['VM Sans'],
                          height: 1.65,
                        ),
                      ),
                    ],
                  )
                : SafeMarkdown(
                    source,
                    key: PageStorageKey('markdown-${m.id}'),
                    scrollable: true,
                    header: header,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _status() {
    final cs = Theme.of(context).colorScheme;
    final local = m.status == 'transcribed' && m.transcribedLocally;
    final failed =
        m.status == 'failed' &&
        (!m.transcriptionComplete || _mode == m.minuteMode);
    return _block(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                _processing
                    ? Icons.graphic_eq_rounded
                    : failed
                    ? Icons.info_outline_rounded
                    : m.audioEncrypted
                    ? Icons.lock_outline_rounded
                    : Icons.lock_open_rounded,
                size: 21,
                color: _teal(context),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _processing
                      ? (m.stage.isEmpty ? '处理中' : m.stage)
                      : failed
                      ? '未完成处理'
                      : local
                      ? '本机转写已完成'
                      : _paused
                      ? '已转写 · 纪要已暂停'
                      : '录音已保存在本机',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (_processing) Text('总进度 ${(m.progress * 100).floor()}%'),
            ],
          ),
          const SizedBox(height: 12),
          if (_processing) ...[
            LinearProgressIndicator(
              value: m.progress.clamp(0, 1),
              color: _teal(context),
              borderRadius: BorderRadius.circular(10),
            ),
            const SizedBox(height: 12),
          ],
          Text(
            _processing
                ? (store.backgroundProcessing
                      ? '可切换应用，通知栏可查看进度。请勿强制停止声笺。'
                      : '后台服务尚未启用，请保持应用在前台。')
                : failed && m.error.isNotEmpty
                ? m.error
                : local
                ? '请核对逐字稿和发言人。继续生成纪要时，经你确认后才会发送文字。'
                : _paused
                ? '核对完成后可用当前逐字稿继续生成纪要，无需重新上传录音。'
                : [
                    if (m.quiet) '本机未确认有明显人声，建议先回听，再决定是否手动转写。',
                    store.externalText
                        ? '可在本机添加纪要。云端处理时，录音由阿里云百炼转写，逐字稿发送至${store.textDestination} 生成纪要。'
                        : '可在本机回听和添加纪要，也可以用阿里云百炼转写录音并生成纪要。',
                    '${supportsOfflineModels ? '在线处理' : ''}${store.estimate(m, mode: _mode)}，以实际用量结算。',
                  ].join('\n'),
            style: TextStyle(color: cs.onSurfaceVariant, height: 1.55),
          ),
          const SizedBox(height: 16),
          if (_processing &&
              m.minuteMode == MinuteMode.markdown &&
              _mode == MinuteMode.markdown &&
              store.markdownDraft.isNotEmpty)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('正在写入草稿 · 尚未保存', style: TextStyle(color: cs.primary)),
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 96,
                    child: SingleChildScrollView(
                      primary: false,
                      reverse: true,
                      child: Text(
                        store.markdownDraft.characters.takeLast(500).toString(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_canEditTurns)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Builder(
                builder: (ctx) => OutlinedButton.icon(
                  onPressed: () =>
                      DefaultTabController.of(ctx)
                          .animateTo(_sideBySide ? 1 : 2),
                  icon: const Icon(Icons.people_outline_rounded, size: 19),
                  label: const Text('核对发言人'),
                ),
              ),
            ),
          if (_processing && m.checkpoint['taskId'] != null)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text('暂停查询后，百炼仍会继续转写并计费。请及时返回领取结果。'),
            ),
          if (_processing)
            OutlinedButton(
              onPressed: store.cancel,
              child: Text(m.checkpoint['taskId'] != null ? '暂停查询' : '暂停处理'),
            )
          else
            FilledButton.icon(
              onPressed: () => store.process(context, m, mode: _mode),
              icon: Icon(
                failed ? Icons.refresh : Icons.auto_awesome_outlined,
                size: 19,
              ),
              label: Text(
                _canEditTurns
                    ? '继续生成纪要'
                    : failed
                    ? (m.checkpoint['taskId'] != null ? '继续查询原任务' : '继续处理')
                    : '转写并生成纪要',
              ),
            ),
          if (!_processing &&
              (bridge.isAndroid || bridge.isIOS) &&
              !m.transcriptionComplete &&
              m.checkpoint['taskId'] == null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _offlineAction(),
            ),
          if (failed && m.checkpoint['taskId'] != null)
            TextButton(
              onPressed: () =>
                  store.process(context, m, mode: _mode, resubmit: true),
              child: const Text('原任务已失败或过期？重新提交'),
            ),
        ],
      ),
    );
  }

  Widget _block(Widget child) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      border: Border.all(
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .065),
      ),
      borderRadius: BorderRadius.circular(16),
    ),
    child: child,
  );

  Widget _minutes() {
    if (_mode == MinuteMode.markdown) return _markdown();
    final cs = Theme.of(context).colorScheme;
    final byId = {for (final s in m.segments) s.id: s};
    final summary = m.minutes['summary']?.toString() ?? '';
    final localNotes = m.status == 'local' && m.minutes.isNotEmpty;
    return ListView(
      key: PageStorageKey('structured-${m.id}'),
      primary: false,
      padding: const EdgeInsets.all(16),
      children: [
        if (_showStatus && !localNotes) _status(),
        if (m.minutesStale) _staleNotice(),
        if (!_showStatus && m.minutes.isEmpty) _emptyDocument(),
        if (_canEditMinutes)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _addEntry,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 20),
                    label: const Text('添加条目'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _reviseMinutes,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    icon: const Icon(
                      Icons.chat_bubble_outline_rounded,
                      size: 18,
                    ),
                    label: const Text('对话修订'),
                  ),
                ),
              ],
            ),
          ),
        if ((_editable && m.minutes.isNotEmpty) || summary.isNotEmpty)
          _block(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      localNotes
                          ? Icons.notes_rounded
                          : Icons.auto_awesome_outlined,
                      color: _teal(context),
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '会议摘要',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (_canEditMinutes)
                      IconButton(
                        tooltip: '编辑摘要',
                        onPressed: () => _editMinute('summary'),
                        icon: const Icon(Icons.edit_outlined, size: 19),
                      ),
                  ],
                ),
                SelectableText(
                  summary.isEmpty ? '这场会议暂无摘要' : summary,
                  style: const TextStyle(height: 1.65, fontSize: 16),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    Text(
                      '${_speakers.length} 个发言人标签',
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      '${m.segments.length} 段发言',
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                    if (m.marks.isNotEmpty)
                      InkWell(
                        onTap: _showMarks,
                        child: Text(
                          '${m.marks.length} 个标记',
                          style: TextStyle(color: _teal(context), fontSize: 13),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        if (m.notes.isNotEmpty)
          _block(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '会议笔记',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 17,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '编辑笔记',
                      onPressed: () => _more('notes'),
                      icon: const Icon(Icons.edit_outlined, size: 19),
                    ),
                  ],
                ),
                SelectableText(m.notes, style: const TextStyle(height: 1.6)),
              ],
            ),
          ),
        for (final section in minuteSections.entries)
          if (_entries(section.key).isNotEmpty)
            _block(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        section.value.$2,
                        color: section.key == 'uncertainties'
                            ? const Color(0xffbf760a)
                            : _teal(context),
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          section.value.$1,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${_entries(section.key).length}',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                  for (final e in _entries(section.key))
                    _entry(section.key, e, byId),
                ],
              ),
            ),
        if (localNotes) _status(),
        if (_editable)
          Text(
            'AI 整理结果仅供参考。轻触时间戳回听原音，核对金额、日期和负责人。',
            style: TextStyle(
              color: cs.onSurfaceVariant,
              fontSize: 12,
              height: 1.5,
            ),
          ),
      ],
    );
  }

  Widget _entry(String section, Map row, Map<String, Segment> byId) {
    final isAction = section == 'actions';
    final isDone = row['done'] == true;
    final hasOwner = isAction || section == 'speakerSummaries';
    final ownerId = row['ownerId']?.toString() ?? '';
    final ownerName = row['ownerName']?.toString().trim() ?? '';
    final owner = ownerId.isEmpty && ownerName.isNotEmpty
        ? ownerName
        : _from(ownerId);
    final due = row['dueText']?.toString().trim() ?? '';
    final refs = (row['evidenceSegmentIds'] as List? ?? [])
        .map((key) => byId[key])
        .whereType<Segment>();
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isAction)
            Checkbox(
              value: isDone,
              activeColor: _teal(context),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
              onChanged: _canEditMinutes && !_savingAction
                  ? (v) => _toggleAction(row, v == true)
                  : null,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasOwner)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      isAction
                          ? '$owner  ·  ${due.isEmpty ? '期限未定' : due}'
                          : owner,
                      style: TextStyle(
                        color: _teal(context),
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                SelectableText(
                  row['text']?.toString() ?? '',
                  style: TextStyle(
                    fontSize: 15.5,
                    height: 1.55,
                    color: isDone ? cs.onSurfaceVariant : cs.onSurface,
                    decoration: isDone ? TextDecoration.lineThrough : null,
                  ),
                ),
                if (refs.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '无原文引用',
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  )
                else
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final s in refs)
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: _teal(context),
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => _listenAt(s.start),
                          icon: const Icon(
                            Icons.play_circle_outline_rounded,
                            size: 16,
                          ),
                          label: Text(
                            _stamp(s.start),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          if (_canEditMinutes)
            IconButton(
              icon: Icon(
                Icons.edit_outlined,
                size: 18,
                color: cs.onSurfaceVariant,
              ),
              tooltip: '编辑条目',
              onPressed: () => _editMinute(section, entry: row),
            ),
        ],
      ),
    );
  }

  Future<void> _renameSpeaker(String id) async {
    final name = await _edit(
      '设置发言人姓名',
      m.names[id] ?? '',
      label: '姓名',
      helper: '修改会同步到本场所有关联发言。留空可恢复匿名标注。',
      allowEmpty: true,
    );
    if (name == null || !mounted || name == (m.names[id] ?? '')) return;
    if (_processing &&
        m.minuteMode == MinuteMode.markdown &&
        !await _prepareTurnEdit()) {
      return;
    }
    m.markTranscriptChanged();
    if (name.isEmpty) {
      m.names.remove(id);
    } else {
      m.names[id] = name;
    }
    await _save();
  }

  static const _pauseNote = '修改会暂停纪要生成，已提交的文字请求可能计费。核对后可在「纪要」页继续，无需重新转写。';

  Future<bool> _prepareTurnEdit({bool confirmed = false}) async {
    if (!_canEditTurns || !mounted) return false;
    if (!_processing) return true;
    if (!confirmed && !await _confirm('暂停纪要并保存修改？', _pauseNote, '暂停并保存')) {
      return false;
    }
    if (!mounted || !_canEditTurns) return false;
    store.pauseForTranscriptEdit(m);
    return true;
  }

  Future<void> _mergeSpeaker(String source) async {
    final target = await _sheet<String>(
      '合并到哪位发言人？',
      (ctx) => [
        for (final id in _speakers.where((id) => id != source))
          ListTile(
            title: Text(_from(id)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.pop(ctx, id),
          ),
      ],
    );
    if (target == null || !mounted) return;
    if (!await _confirm(
          '合并本场发言？',
          '“${_from(source)}”的发言和关联事项将归入“${_from(target)}”。合并只在这场会议中生效，无法撤销。'
              '${_processing ? "\n\n$_pauseNote" : ""}',
          _processing ? '暂停并合并' : '确认合并',
        ) ||
        !mounted) {
      return;
    }
    if (!await _prepareTurnEdit(confirmed: true)) return;
    for (final s in m.segments) {
      if (s.speaker == source) s.speaker = target;
    }
    for (final section in minuteSections.keys) {
      for (final row in _entries(section)) {
        if (row['ownerId'] == source) row['ownerId'] = target;
      }
    }
    m.names.remove(source);
    m.markTranscriptChanged();
    await _save();
  }

  Widget _participants() {
    final grouped = <String, List<Segment>>{};
    final pending = m.segments.where((s) => s.speaker == 'unknown').toList();
    for (final s in m.segments.where(_hasLabel)) {
      (grouped[s.speaker] ??= []).add(s);
    }
    final cs = Theme.of(context).colorScheme;
    return ListView(
      primary: false,
      padding: const EdgeInsets.all(16),
      children: [
        if (!_canEditTurns && !_editable) _status(),
        if (_processing && _canEditTurns)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              m.minuteMode == MinuteMode.markdown
                  ? '生成 Markdown 时会发送发言人显示名。修改姓名将暂停生成，核对后可继续。'
                  : '纪要生成中，现在就能改名。改名不会暂停生成，也不会把姓名作为标签发给模型。',
            ),
          ),
        if (_canEditTurns && pending.isNotEmpty)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.person_search_outlined),
            title: Text('${pending.length} 段发言待确认'),
            subtitle: const Text('逐条指定已有发言人或新建标签。'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _editSegment(pending.first),
          )
        else if (grouped.isEmpty && (_editable || _canEditTurns))
          const Text('未识别到独立发言，可在逐字稿中手动更正。'),
        if (grouped.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              '云端模型按整场录音分配匿名编号，编号只在本次会议中使用。重叠发言或噪声可能影响识别，试听后可改名或合并。',
              style: TextStyle(color: cs.onSurfaceVariant, height: 1.5),
            ),
          ),
        for (final group in grouped.entries)
          _person(group.key, group.value, grouped.length > 1),
      ],
    );
  }

  Widget _person(String id, List<Segment> speech, bool canMerge) {
    final duration = speech.fold<int>(0, (sum, s) => sum + s.end - s.start);
    final samples = speech
        .where((s) => !s.overlap && s.end - s.start >= 1500)
        .take(3)
        .toList();
    if (samples.isEmpty) samples.add(speech.first);
    final cs = Theme.of(context).colorScheme;
    return _block(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: _teal(context).withValues(alpha: .12),
                foregroundColor: _teal(context),
                child: const Icon(Icons.person_outline_rounded),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _from(id),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                      ),
                    ),
                    Text(
                      '${speech.length} 段  ·  ${_stamp(duration)}',
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              if (_canEditTurns)
                IconButton(
                  tooltip: '设置姓名',
                  onPressed: () => _renameSpeaker(id),
                  icon: const Icon(Icons.edit_outlined, size: 20),
                ),
            ],
          ),
          const SizedBox(height: 10),
          for (final s in samples)
            InkWell(
              onTap: () => audio.listenAt(s.start),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      Icons.play_circle_outline_rounded,
                      size: 19,
                      color: _teal(context),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _stamp(s.start),
                      style: TextStyle(fontSize: 13, color: _teal(context)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        s.text.isEmpty ? s.raw : s.text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_canEditTurns && canMerge)
            TextButton.icon(
              onPressed: () => _mergeSpeaker(id),
              icon: const Icon(Icons.merge_rounded, size: 18),
              label: const Text('合并发言人'),
            ),
        ],
      ),
    );
  }

  String _freshSpeaker() {
    final known = {..._speakers, ...m.names.keys};
    var i = 1;
    while (known.contains('S$i')) {
      i++;
    }
    return 'S$i';
  }

  Future<void> _editSegment(Segment s) async {
    String id = s.speaker.isEmpty ? 'unknown' : s.speaker;
    final fresh = _freshSpeaker();
    final original = s.text.isEmpty ? s.raw : s.text;
    final result = await _edit(
      '修改发言',
      original,
      multi: true,
      label: '校订文本',
      helper:
          '${_stamp(s.start)} – ${_stamp(s.end)}  ·  保留原始转写。'
          '${_editable ? "修改后可从右上角重新生成纪要。" : "修改后可在「纪要」页继续生成。"}',
      extra: (update) => DropdownButtonFormField<String>(
        initialValue: id,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '发言人'),
        items: [
          for (final speaker in _speakers)
            DropdownMenuItem(
              value: speaker,
              child: Text(_from(speaker), overflow: TextOverflow.ellipsis),
            ),
          const DropdownMenuItem(value: 'unknown', child: Text('发言人待确认')),
          const DropdownMenuItem(value: 'overlap', child: Text('多人重叠')),
          DropdownMenuItem(value: fresh, child: Text('新建${_from(fresh)}')),
        ],
        onChanged: (v) => update(() => id = v ?? id),
      ),
    );
    if (result == null || !mounted) return;
    if (s.speaker == id && original == result) return;
    if (!await _prepareTurnEdit()) return;
    if (s.speaker != id) {
      s.speaker = id;
      s.overlap = id == 'overlap';
    }
    if (original != result) s.text = result;
    m.markTranscriptChanged();
    await _save();
  }

  /// Keep recognized raw text intact on the original row. Only the editable
  /// transcript is split, so the raw view can reconstruct the source segment.
  Future<void> _split(Segment s) async {
    final at = audio.ms;
    if (at <= s.start || at >= s.end) {
      _notify('请先将播放头移到这段发言中需要拆分的位置');
      return;
    }
    await audio.pause();
    if (!mounted) return;
    final text = s.text.isEmpty ? s.raw : s.text;
    final chars = text.characters;
    if (chars.length < 2) {
      _notify('这段文字过短，无法拆分');
      return;
    }
    int cut = ((at - s.start) / (s.end - s.start) * chars.length).round().clamp(
      1,
      chars.length - 1,
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          title: const Text('按播放位置拆分'),
          content: SizedBox(
            width: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('切分时间  ${_stamp(at)}。拖动滑块调整文字分界，原始转写保持完整。'),
                const SizedBox(height: 16),
                Text(chars.take(cut).toString()),
                const Divider(),
                Text(
                  chars.skip(cut).toString(),
                  style: TextStyle(color: _teal(ctx)),
                ),
                if (chars.length > 2)
                  Slider(
                    value: cut.toDouble(),
                    min: 1,
                    max: chars.length - 1.0,
                    onChanged: (v) => update(() => cut = v.round()),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('拆分'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final first = chars.take(cut).toString().trim(),
        last = chars.skip(cut).toString().trim();
    if (first.isEmpty || last.isEmpty) {
      _notify('请保留两段非空发言');
      return;
    }
    if (!await _prepareTurnEdit()) return;
    final tail = Segment(
      id: 't$at',
      start: at,
      end: s.end,
      speaker: s.speaker,
      text: last,
      overlap: s.overlap,
    );
    s.text = first;
    s.end = at;
    m.segments.insert(m.segments.indexOf(s) + 1, tail);
    m.markTranscriptChanged();
    for (final key in minuteSections.keys) {
      for (final entry in _entries(key)) {
        final refs = entry['evidenceSegmentIds'];
        if (refs is List && refs.contains(s.id)) {
          entry['evidenceSegmentIds'] = [
            for (final ref in refs) ...[ref, if (ref == s.id) tail.id],
          ];
        }
      }
    }
    await _save();
  }
}

class _Transcript extends StatefulWidget {
  const _Transcript(this.detail, {super.key});
  final _DetailState detail;

  @override
  State<_Transcript> createState() => _TranscriptState();
}

class _TranscriptState extends State<_Transcript> {
  _DetailState get page => widget.detail;
  final _search = TextEditingController();
  final _anchorKey = GlobalKey();
  final _controller = ScrollController(keepScrollOffset: false);
  int _anchor = 0;
  String? _person;
  bool _raw = false;

  @override
  void dispose() {
    _search.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _refresh({bool locate = false}) {
    if (_controller.hasClients) _controller.jumpTo(0);
    setState(() {
      _anchor = 0;
      if (locate) {
        _search.clear();
        _person = null;
        _raw = false;
        final current = page.audio.ms;
        final index = page.m.segments.lastIndexWhere((s) => s.start <= current);
        if (index > 0) _anchor = index;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final m = page.m;
    if (m.segments.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!page._editable && !page._sideBySide)
            page._status()
          else
            const Padding(
              padding: EdgeInsets.all(28),
              child: Text(
                '转写完成后，可在这里搜索发言、修改姓名并回听原音。',
                textAlign: TextAlign.center,
              ),
            ),
        ],
      );
    }
    final query = _search.text.trim().toLowerCase();
    final filters = [
      ...page._speakers,
      if (m.segments.any((s) => s.speaker == 'unknown')) 'unknown',
    ];
    if (_person != null && !filters.contains(_person)) _person = null;
    final rows = m.segments.where((s) {
      if (_raw && s.raw.isEmpty) return false;
      if (_person != null && s.speaker != _person) return false;
      return query.isEmpty ||
          _text(s).toLowerCase().contains(query) ||
          page._from(s.speaker).toLowerCase().contains(query);
    }).toList();
    final anchor = rows.isEmpty ? 0 : _anchor.clamp(0, rows.length - 1);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (_) => _refresh(),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: '搜索逐字稿',
                    isDense: true,
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            onPressed: () {
                              _search.clear();
                              _refresh();
                            },
                            tooltip: '清空',
                            icon: const Icon(Icons.close, size: 18),
                          ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                    filled: true,
                    fillColor: cs.surface,
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '按发言人筛选',
                icon: Icon(
                  Icons.filter_list_rounded,
                  color: _person == null ? null : _teal(context),
                ),
                onSelected: (id) {
                  _person = id.isEmpty ? null : id;
                  _refresh();
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: '', child: Text('所有发言人')),
                  for (final id in filters)
                    PopupMenuItem(value: id, child: Text(page._from(id))),
                ],
              ),
              IconButton(
                tooltip: '定位当前发言',
                onPressed: () => _refresh(locate: true),
                icon: const Icon(Icons.my_location_rounded),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_person == null ? '全部' : page._from(_person!)}  ·  ${rows.length} 段',
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  _raw = !_raw;
                  _refresh();
                },
                icon: Icon(
                  _raw ? Icons.fact_check_outlined : Icons.history_rounded,
                  size: 17,
                ),
                label: Text(_raw ? '查看校订稿' : '查看原始转写'),
              ),
            ],
          ),
        ),
        if (rows.isEmpty)
          const Expanded(child: Center(child: Text('没有匹配的发言')))
        else
          Expanded(
            child: CustomScrollView(
              controller: _controller,
              center: _anchorKey,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                if (anchor > 0)
                  SliverList.builder(
                    itemCount: anchor,
                    itemBuilder: (_, i) => _row(rows[anchor - i - 1]),
                  ),
                SliverList.builder(
                  key: _anchorKey,
                  itemCount: rows.length - anchor,
                  itemBuilder: (_, i) => _row(rows[anchor + i]),
                ),
              ],
            ),
          ),
      ],
    );
  }

  String _text(Segment s) => _raw || s.text.isEmpty ? s.raw : s.text;

  Widget _row(Segment s) {
    final cs = Theme.of(context).colorScheme;
    final editable = page._canEditTurns && !_raw;
    return ListenableBuilder(
      listenable: page.audio,
      builder: (ctx, child) {
        final active = s.start <= page.audio.ms && s.end > page.audio.ms;
        return Material(
          color: active
              ? _teal(context).withValues(alpha: .08)
              : Colors.transparent,
          child: InkWell(
            onTap: () => page.audio.listenAt(s.start),
            onLongPress: editable ? () => page._editSegment(s) : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 14),
              child: child,
            ),
          ),
        );
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.play_circle_outline_rounded,
                size: 17,
                color: _teal(context),
              ),
              const SizedBox(width: 6),
              Text(
                _stamp(s.start),
                style: TextStyle(color: _teal(context), fontSize: 13),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: InkWell(
                  onTap: editable && page._hasLabel(s)
                      ? () => page._renameSpeaker(s.speaker)
                      : null,
                  child: Text(
                    s.overlap && page._hasLabel(s)
                        ? '${page._from(s.speaker)} · 重叠'
                        : page._from(s.speaker),
                    style: TextStyle(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (editable)
                PopupMenuButton<String>(
                  tooltip: '编辑发言',
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('修改文字或发言人')),
                    if (page._hasLabel(s))
                      const PopupMenuItem(
                        value: 'name',
                        child: Text('设置这位发言人的姓名'),
                      ),
                    const PopupMenuItem(value: 'split', child: Text('在播放位置拆分')),
                  ],
                  onSelected: (action) {
                    switch (action) {
                      case 'edit':
                        page._editSegment(s);
                      case 'name':
                        page._renameSpeaker(s.speaker);
                      case 'split':
                        page._split(s);
                    }
                  },
                  icon: const Icon(Icons.more_horiz_rounded, size: 21),
                )
              else
                const SizedBox(height: 42),
            ],
          ),
          if (bridge.isBrowser || page._sideBySide)
            SelectionArea(
              child: Text(
                _text(s),
                style: const TextStyle(fontSize: 16, height: 1.58),
              ),
            )
          else
            Text(_text(s), style: const TextStyle(fontSize: 16, height: 1.58)),
        ],
      ),
    );
  }
}
