import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../ai/offline_models.dart';
import '../models.dart';
import '../store.dart';
import '../ui/offline_models.dart';
import 'entry.dart';

void openJournal(BuildContext context) {
  Navigator.push<void>(
    context,
    MaterialPageRoute(builder: (_) => const JournalPage()),
  );
}

class JournalTile extends StatelessWidget {
  const JournalTile({super.key});

  @override
  Widget build(BuildContext context) {
    final journal = store.journal;
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: journal,
      builder: (_, _) => Card(
        color: journal.active ? colors.primaryContainer : null,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 4,
          ),
          leading: Icon(Icons.graphic_eq_rounded, color: colors.primary),
          title: Text(
            journal.active ? (journal.paused ? '长录音已暂停' : '长录音中') : '每日记录',
          ),
          subtitle: Text(
            journal.active
                ? '${durationLabel(journal.elapsed, full: true)} · 点击管理'
                : journal.error.isNotEmpty
                ? journal.error
                : journal.decoding
                ? '本机转写中'
                : '长录音 · 只保留人声，晚上自动总结',
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => openJournal(context),
        ),
      ),
    );
  }
}

class JournalPage extends StatefulWidget {
  const JournalPage({super.key});
  @override
  State<JournalPage> createState() => _JournalPageState();
}

class _JournalPageState extends State<JournalPage> {
  final journal = store.journal;
  String? selected;
  bool location = false;
  VoiceClip? playing;
  Timer? playback;

  Future<void> start() async {
    if (!offlineModels.ready) {
      await showModelProgress(context, journal: true);
      return;
    }
    if (store.busy ||
        store.recording != null ||
        (store.running && !journal.decoding)) {
      toast(context, '请先结束当前录音或处理任务');
      return;
    }
    if (!await confirm(
      context,
      '开始长录音？',
      '请先告知在场的人并取得同意。锁屏或切到后台后麦克风仍会工作，可能增加耗电。人声检测可能误收电视或环境音。\n\n'
          '片段和转写仅加密保存在本机，不上传，也不包含在会议备份中。'
          '${location ? '本次会使用定位，给片段附上大致坐标。拒绝定位仍可录音。' : '本次不记录位置。'}',
      '已获同意，开始',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => selected = null);
    await journal.start(location: location);
  }

  Future<void> play(VoiceClip clip) async {
    playback?.cancel();
    try {
      if (playing == clip) {
        await audio.invokeMethod('stopPlayer');
        if (mounted) setState(() => playing = null);
        return;
      }
      setState(() => playing = clip);
      await audio.invokeMethod('play', {
        'dir': journal.path(clip),
        'ms': 0,
        'speed': 1.0,
      });
      if (!mounted || playing != clip) return;
      playback = Timer.periodic(const Duration(milliseconds: 350), (
        timer,
      ) async {
        try {
          final state = await audio.invokeMapMethod<String, dynamic>(
            'position',
          );
          if (state?['playing'] == true) return;
        } catch (_) {
          // Restore controls even when the audio route disappears.
        }
        timer.cancel();
        if (mounted && playing == clip) setState(() => playing = null);
      });
    } catch (e) {
      if (mounted) {
        setState(() => playing = null);
        toast(context, issue(e));
      }
    }
  }

  Future<void> remove(List<VoiceClip> clips) async {
    if (!await confirm(
      context,
      '删除 ${clips.length} 段记录？',
      '录音、位置和转写将从本机删除，当天总结也会更新。此操作无法撤销。',
      '删除',
    )) {
      return;
    }
    try {
      if (clips.contains(playing)) await play(playing!);
      await journal.delete(clips);
    } catch (_) {
      if (mounted) toast(context, '未能完成删除，请检查本机存储');
    }
  }

  @override
  void dispose() {
    playback?.cancel();
    if (playing != null) unawaited(audio.invokeMethod<void>('stopPlayer'));
    super.dispose();
  }

  Widget controls(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? [const Color(0xff1b3735), const Color(0xff202b29)]
              : [const Color(0xffdef4eb), const Color(0xffedf6f3)],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  journal.active
                      ? journal.paused
                            ? Icons.pause_circle_outline
                            : Icons.circle
                      : Icons.graphic_eq_rounded,
                  size: journal.active ? 13 : 24,
                  color: journal.active && !journal.paused
                      ? const Color(0xffd94238)
                      : colors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    journal.active
                        ? journal.paused
                              ? '长录音已暂停'
                              : '长录音中'
                        : '长录音',
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                Icon(
                  Icons.lock_outline_rounded,
                  size: 15,
                  color: colors.primary,
                ),
                const SizedBox(width: 4),
                Text(
                  '本机加密',
                  style: TextStyle(color: colors.primary, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (journal.active) ...[
              Text(
                durationLabel(journal.elapsed, full: true),
                style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (journal.locating && !journal.paused)
                Text(
                  journal.place == null ? '暂无可用位置' : '大致位置  ${journal.place}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: journal.changing
                          ? null
                          : () => journal.control(
                              journal.paused ? 'resume' : 'pause',
                            ),
                      child: Text(journal.paused ? '继续' : '暂停'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: journal.changing
                          ? null
                          : () => journal.control('stop'),
                      child: const Text('结束录音'),
                    ),
                  ),
                ],
              ),
            ] else ...[
              const Text('锁屏后持续检测人声，只保存语音片段。转写和总结均在本机完成。'),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('记录大致位置'),
                value: location,
                onChanged: journal.changing
                    ? null
                    : (v) => setState(() => location = v),
              ),
              FilledButton.icon(
                onPressed: journal.changing ? null : start,
                icon: const Icon(Icons.graphic_eq_rounded),
                label: Text(
                  journal.changing
                      ? '正在准备…'
                      : offlineModels.ready
                      ? '开始长录音'
                      : '准备离线转写模型',
                ),
              ),
            ],
            if (journal.error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  journal.error,
                  style: TextStyle(color: colors.error),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget tile(VoiceClip clip) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${clip.time}   ·   ${durationLabel(clip.ms)}'),
              ),
              IconButton(
                tooltip: playing == clip
                    ? '停止回听'
                    : journal.active
                    ? '结束录音后可回听'
                    : '回听',
                color: Theme.of(context).colorScheme.primary,
                onPressed: journal.active ? null : () => play(clip),
                icon: Icon(
                  playing == clip
                      ? Icons.stop_circle_outlined
                      : Icons.play_circle_outline_rounded,
                ),
              ),
              IconButton(
                tooltip: '删除片段',
                onPressed: () => remove([clip]),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ),
          if (clip.place != null)
            Text(
              '大致位置  ${clip.place}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          Padding(
            padding: const EdgeInsets.only(top: 4, right: 12),
            child: clip.failed
                ? TextButton(
                    onPressed: () => journal.retry(clip),
                    child: const Text('转写失败，点此重试'),
                  )
                : Text(
                    clip.text == null
                        ? '等待本机转写…'
                        : clip.text!.isEmpty
                        ? '未识别出文字'
                        : clip.text!,
                  ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('每日记录')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660),
          child: ListenableBuilder(
            listenable: Listenable.merge([journal, offlineModels]),
            builder: (context, _) {
              final today = dayOf(DateTime.now());
              final days = {today, ...journal.clips.map((c) => c.day)}.toList()
                ..sort((a, b) => b.compareTo(a));
              final day = days.contains(selected) ? selected! : today;
              final clips = journal.onDay(day).toList().reversed.toList();
              final summary = journal.summaries[day];
              final pending = clips.where((c) => c.text == null).length;
              return ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                itemCount: clips.length + 1,
                itemBuilder: (context, i) {
                  if (i > 0) {
                    return Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: tile(clips[i - 1]),
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      controls(context),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          DropdownButton<String>(
                            value: day,
                            items: [
                              for (final d in days)
                                DropdownMenuItem(
                                  value: d,
                                  child: Text(d == today ? '今天' : d),
                                ),
                            ],
                            onChanged: (value) =>
                                setState(() => selected = value),
                          ),
                          const Spacer(),
                          if (clips.isNotEmpty)
                            IconButton(
                              tooltip: '删除当天记录',
                              onPressed: () => remove(clips),
                              icon: const Icon(Icons.delete_outline_rounded),
                            ),
                        ],
                      ),
                      if (clips.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 28),
                          child: Text(
                            '还没有语音片段\n每天 21:00 在本机整理重点和待办',
                            textAlign: TextAlign.center,
                          ),
                        )
                      else ...[
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.nights_stay_outlined,
                                      size: 20,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      '每日总结',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                          ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                if (summary != null)
                                  for (final section in summary.split('\n\n'))
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: 6,
                                        bottom: 4,
                                      ),
                                      child: Text.rich(
                                        TextSpan(
                                          children: [
                                            if (section.contains('\n'))
                                              TextSpan(
                                                text:
                                                    '${section.split('\n').first}\n',
                                                style: TextStyle(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .primary,
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            TextSpan(
                                              text: section.substring(
                                                section.indexOf('\n') + 1,
                                              ),
                                              style: const TextStyle(
                                                height: 1.7,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    )
                                else
                                  const Text('每天 21:00 自动整理。应用被系统挂起时，下次打开补做。'),
                                if (summary == null)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton(
                                      onPressed: () => journal.summarize(day),
                                      child: const Text('现在总结'),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          '${clips.length} 段语音 · ${durationLabel(clips.fold<int>(0, (sum, c) => sum + c.ms))}${pending > 0 ? ' · $pending 段未转写' : ''}',
                        ),
                      ],
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    ),
  );
}
