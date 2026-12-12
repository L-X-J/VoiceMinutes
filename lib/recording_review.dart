import 'package:material_ui/material_ui.dart';

import 'models.dart';
import 'recording_signal.dart';
import 'store.dart';

enum _Choice { save, archive, discard }

Future<bool> confirmDiscardRecording(BuildContext context) =>
    confirm(context, '放弃这段录音？', '录音文件和所有标记将永久删除。', '放弃录音');

/// Called after the recording and its pending decision are durably saved.
/// Only an ordinary save should open the detail page. A quiet recording may
/// be played back there, but requires separate consent for transcription.
Future<bool> reviewRecording(
  BuildContext context,
  Meeting meeting, {
  bool automatic = true,
  Store? library,
}) async {
  final state = library ?? store;
  bool pending() => meeting.pendingReview && state.meetings.contains(meeting);
  if (!pending() || meeting.ms <= 0) return false;
  final auto = automatic && state.automaticReady && !state.running;
  final signal = await checkRecordingSignal(
    meeting.ms,
    (start, end) => state.read(meeting, start, end),
  );
  if (!context.mounted ||
      ModalRoute.of(context)?.isCurrent == false ||
      !pending()) {
    return false;
  }
  final quiet = signal != RecordingSignal.likelySpeech;
  final short = meeting.ms < Duration.millisecondsPerMinute;
  final choice = short || quiet
      ? await _choose(
          context,
          meeting,
          signal,
          automatic: auto && !quiet,
          textDestination: state.textDestination,
        )
      : _Choice.save;
  if (choice == null || !pending()) return false;
  if (choice == _Choice.discard) {
    await state.delete(meeting);
    return false;
  }

  final previous = (quiet: meeting.quiet, archived: meeting.archived);
  meeting
    ..pendingReview = false
    ..quiet = quiet
    ..archived = choice == _Choice.archive;
  try {
    await state.save();
  } catch (_) {
    meeting
      ..pendingReview = true
      ..quiet = previous.quiet
      ..archived = previous.archived;
    rethrow;
  }
  if (choice == _Choice.archive) {
    if (context.mounted) toast(context, '已存档到本机会议库，未上传');
    return false;
  }
  return true;
}

Future<_Choice?> _choose(
  BuildContext context,
  Meeting meeting,
  RecordingSignal signal, {
  required bool automatic,
  required String textDestination,
}) {
  final short = meeting.ms < Duration.millisecondsPerMinute;
  final duration = meeting.ms < 1000 ? '不足 1 秒' : durationLabel(meeting.ms);
  final warning = switch (signal) {
    RecordingSignal.quiet => '未检测到明显人声',
    RecordingSignal.unavailable => '暂时无法检查录音',
    RecordingSignal.likelySpeech => '',
  };
  final description = warning.isNotEmpty
      ? '${short ? '$warning，' : ''}本次不会自动上传。建议保存后先回听，再决定是否手动转写。'
      : automatic
      ? '保存后，录音交由百炼转写，文字发至$textDestination生成纪要，按量计费。选择存档则只保留在本机。'
      : '保存后可立即回听，也可以先存档，稍后从会议库打开。两种方式都不会自动上传。';

  return showDialog<_Choice>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        scrollable: true,
        title: Text(short ? '录音不足 1 分钟' : warning),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${meeting.title} · $duration',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Text(description),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, _Choice.save),
              icon: const Icon(Icons.library_music_outlined),
              label: Text(automatic ? '保存并自动转写' : '保存到会议库'),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.pop(ctx, _Choice.archive),
              icon: const Icon(Icons.archive_outlined),
              label: const Text('仅本机存档'),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () async {
                if (await confirmDiscardRecording(ctx) && ctx.mounted) {
                  Navigator.pop(ctx, _Choice.discard);
                }
              },
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.error,
              ),
              child: const Text('放弃录音'),
            ),
          ],
        ),
      ),
    ),
  );
}
