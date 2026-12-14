import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'platforms/bridge.dart' show isBrowser;

import 'audio_storage.dart';
import 'models.dart';
import 'recording_review.dart';
import 'store.dart';

export 'recording_review.dart' show reviewRecording;

class RecorderPage extends StatefulWidget {
  const RecorderPage({super.key});
  @override
  State<RecorderPage> createState() => _RecorderState();
}

class _RecorderState extends State<RecorderPage> {
  final List<double> peaks = List.filled(68, 0, growable: true);
  Timer? timer;
  bool locking = false, ticking = false;
  late final Meeting meeting = store.recording!;
  @override
  void initState() {
    super.initState();
    meeting;
    timer = Timer.periodic(const Duration(milliseconds: 140), (_) => tick());
  }

  Future<void> tick() async {
    if (locking || ticking || !mounted || !isCurrent) {
      return;
    }
    ticking = true;
    try {
      final ended = await store.syncMic();
      // The recorder can still be mounted while its route is animating out.
      if (!mounted || locking || !isCurrent) {
        return;
      }
      if (store.recording == null) {
        finish(ended);
        return;
      }
      if (store.micState == 'recording') {
        peaks.removeAt(0);
        peaks.add(store.level);
      }
      setState(() {});
    } catch (e) {
      if (mounted) {
        timer?.cancel();
        toast(context, issue(e));
      }
    } finally {
      ticking = false;
    }
  }

  bool get isCurrent => ModalRoute.of(context)?.isCurrent == true;

  // Notification stop may win a race with an in-flight status poll or pause.
  Meeting? get stoppedMeeting =>
      store.recording == null && meeting.pendingReview ? meeting : null;

  void finish(Meeting? ended, {bool discard = false}) {
    if (!mounted || !isCurrent || store.recording != null) return;
    timer?.cancel();
    if (store.micError.isNotEmpty) {
      toast(context, store.micError);
    } else if (!discard && (ended ?? stoppedMeeting) == null) {
      toast(context, '没有录到音频，请检查麦克风后重试');
    }
    Navigator.pop(context, discard ? null : ended ?? stoppedMeeting);
  }

  Future<void> act(String command) async {
    if (locking) return;
    setState(() => locking = true);
    try {
      if (command == 'stop' || command == 'discard') {
        final discard = command == 'discard';
        if (discard && !await confirmDiscardRecording(context)) {
          return;
        }
        final m = store.recording == null ? stoppedMeeting : await store.stop();
        final ended = m ?? stoppedMeeting;
        if (discard && ended != null) await store.delete(ended);
        finish(ended, discard: discard);
      } else if (command == 'mark') {
        if (meeting.marks.isEmpty || meeting.ms - meeting.marks.last > 500) {
          meeting.marks.add(meeting.ms);
          await store.save();
        }
      } else {
        await audio.invokeMethod(command);
        final ended = await store.syncMic();
        if (store.recording == null) finish(ended);
      }
    } catch (e) {
      if (mounted) toast(context, issue(e));
    } finally {
      if (mounted) setState(() => locking = false);
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final paused = store.micState == 'paused';
    const red = Color(0xffd94238);
    return PopScope(
      canPop: !locking,
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: '最小化，继续录音',
            onPressed: locking ? null : () => Navigator.pop(context),
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
          ),
          actions: [
            TextButton(
              onPressed: locking ? null : () => act('discard'),
              child: const Text('放弃'),
            ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 18,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Column(
                        children: [
                          Text(
                            meeting.title,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 26),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                paused ? Icons.pause_rounded : Icons.circle,
                                size: 12,
                                color: paused ? c.primary : red,
                              ),
                              const SizedBox(width: 8),
                              Text(paused ? '录音已暂停' : '正在录音'),
                            ],
                          ),
                          const SizedBox(height: 8),
                          FittedBox(
                            child: Text(
                              durationLabel(meeting.ms, full: true),
                              style: const TextStyle(
                                fontFeatures: [FontFeature.tabularFigures()],
                                fontSize: 60,
                                fontWeight: FontWeight.w500,
                                letterSpacing: -2,
                              ),
                            ),
                          ),
                          Text(
                            store.micError.isEmpty
                                ? (isBrowser
                                      ? '请保持页面打开，锁屏或切换标签页可能中断录音'
                                      : '锁屏或切换应用后仍可继续录音')
                                : store.micError,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: c.onSurfaceVariant,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 8),
                          AudioStorageLabel(encrypted: meeting.audioEncrypted),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        height: 134,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            for (int i = 0; i < peaks.length; i++)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 0.9,
                                  ),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: paused
                                          ? c.outline
                                          : c.primary.withValues(
                                              alpha:
                                                  0.2 + 0.8 * i / peaks.length,
                                            ),
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                    child: SizedBox(
                                      height:
                                          4 + 124 * sqrt(peaks[i].clamp(0, 1)),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      SizedBox(
                        height: 48,
                        child: meeting.marks.isEmpty
                            ? Center(
                                child: Text(
                                  '点击标记，稍后快速定位重点',
                                  style: TextStyle(
                                    color: c.onSurfaceVariant,
                                    fontSize: 13,
                                  ),
                                ),
                              )
                            : ListView(
                                scrollDirection: Axis.horizontal,
                                reverse: true,
                                children: [
                                  for (final t in meeting.marks.reversed)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 5),
                                      child: Chip(
                                        avatar: const Icon(
                                          Icons.flag_rounded,
                                          size: 15,
                                        ),
                                        label: Text(durationLabel(t)),
                                      ),
                                    ),
                                ],
                              ),
                      ),
                      const SizedBox(height: 24),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _control('标记', Icons.flag_outlined, 'mark'),
                          Column(
                            children: [
                              SizedBox.square(
                                dimension: 84,
                                child: FilledButton(
                                  style: FilledButton.styleFrom(
                                    shape: const CircleBorder(
                                      side: BorderSide(
                                        width: 4,
                                        color: Color(0x44ff6658),
                                      ),
                                    ),
                                    backgroundColor: red,
                                    padding: EdgeInsets.zero,
                                  ),
                                  onPressed: locking ? null : () => act('stop'),
                                  child: const Icon(
                                    Icons.stop_rounded,
                                    size: 46,
                                    color: Colors.white,
                                    semanticLabel: '结束录音',
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              const Text(
                                '结束录音',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                          _control(
                            paused ? '继续' : '暂停',
                            paused
                                ? Icons.play_arrow_rounded
                                : Icons.pause_rounded,
                            paused ? 'resume' : 'pause',
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _control(String label, IconData icon, String key) => Column(
    children: [
      IconButton.filledTonal(
        onPressed: locking ? null : () => act(key),
        icon: Icon(icon, size: 30),
        padding: const EdgeInsets.all(16),
      ),
      const SizedBox(height: 12),
      Text(label),
    ],
  );
}
