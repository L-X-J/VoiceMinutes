import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../store.dart';
import '../usage.dart';

final _number = NumberFormat.decimalPattern('zh_CN');

String _money(String currency, double amount) {
  final prefix = switch (currency) {
    'CNY' => '¥',
    'USD' => 'US\$',
    _ => '$currency ',
  };
  if (amount > 0 && amount < .000001) return '<${prefix}0.000001';
  return '$prefix${amount.toStringAsFixed(6)}';
}

class UsageTotals {
  UsageTotals(Iterable<UsageRecord> items) {
    for (final item in items) {
      count++;
      input = _sum(input, item.inputTokens);
      output = _sum(output, item.outputTokens);
      duration = _sum(duration, item.durationMs);
      total = _sum(total, item.totalTokens);
      if (item.amount == null || item.currency == null) {
        missing++;
      } else {
        final key = (item.amountSource, item.currency!);
        amounts[key] = (amounts[key] ?? 0) + item.amount!;
      }
    }
  }

  int? input, output, duration, total;
  int count = 0, missing = 0;
  final amounts = <(AmountSource, String), double>{};

  static int? _sum(int? sum, int? next) =>
      next == null ? sum : (sum ?? 0) + next;

  String get metrics =>
      [
        if (duration != null) '音频 ${durationLabel(duration!)}',
        if (input != null) '输入 ${_number.format(input)}',
        if (output != null) '输出 ${_number.format(output)}',
        if (total != null && input == null && output == null)
          _number.format(total),
      ].join(' · ') +
      (input != null || output != null || total != null ? ' Token' : '');

  String get costs => [
    for (final entry in amounts.entries)
      '${entry.key.$1.label} ${_money(entry.key.$2, entry.value)}',
    if (missing > 0) '$missing 次费用未知',
  ].join(' · ');

  String get summary => [
    if (metrics.isNotEmpty) metrics,
    if (costs.isNotEmpty) costs,
  ].join(' · ');
}

String _group(UsageRecord row) => switch (row.stage) {
  UsageStage.asr => '语音转写',
  UsageStage.revision => '对话修订',
  _ => MinuteMode.parse(row.mode).label,
};

IconData _icon(UsageRecord row) => switch (row.stage) {
  UsageStage.asr => Icons.graphic_eq_rounded,
  UsageStage.revision => Icons.chat_bubble_outline_rounded,
  _ => Icons.description_outlined,
};

Future<void> showUsageDetails(BuildContext context, Meeting meeting) =>
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
          child: ListenableBuilder(
            listenable: store,
            builder: (_, _) => UsageDetails(meeting: meeting),
          ),
        ),
      ),
    );

class UsageDetails extends StatelessWidget {
  const UsageDetails({super.key, required this.meeting});
  final Meeting meeting;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final entries = meeting.usage;
    final totals = UsageTotals(entries);
    final groups = <String, List<UsageRecord>>{};
    final tasks = <String, int>{};
    for (final entry in entries) {
      tasks.putIfAbsent(entry.taskId, () => tasks.length + 1);
    }
    for (final entry in entries.reversed) {
      (groups[_group(entry)] ??= []).add(entry);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 10, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '本场会议用量与费用',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      meeting.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '关闭用量明细',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        const Divider(),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(18),
            children: [
              if (entries.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: Text('暂无历史用量记录')),
                )
              else ...[
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primaryContainer.withValues(alpha: .5),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '本场累计 · ${totals.count} 次调用',
                          style: theme.textTheme.labelLarge,
                        ),
                        const SizedBox(height: 6),
                        for (final entry in totals.amounts.entries)
                          Text(
                            '${entry.key.$1.label}  ${_money(entry.key.$2, entry.value)}',
                            style: theme.textTheme.titleLarge?.copyWith(
                              color: colors.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        if (totals.metrics.isNotEmpty)
                          Text(
                            totals.metrics,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              height: 1.9,
                            ),
                          ),
                        if (totals.missing > 0)
                          Text('${totals.missing} 次费用未知，未计入合计。'),
                        const SizedBox(height: 6),
                        Text(
                          '仅汇总已知用量。按币种和金额来源分别统计，以服务商账单为准。',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
                if (store.usageWriteFailed)
                  TextButton.icon(
                    icon: const Icon(Icons.sync_problem),
                    label: const Text('用量尚未保存，点击重试本机保存'),
                    onPressed: () async {
                      try {
                        await store.save();
                      } catch (_) {
                        if (context.mounted) toast(context, '请检查可用空间后再试');
                      }
                    },
                  ),
                const SizedBox(height: 12),
                for (final group in groups.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Card(
                      clipBehavior: Clip.antiAlias,
                      child: ExpansionTile(
                        key: PageStorageKey(group.key),
                        shape: const Border(),
                        collapsedShape: const Border(),
                        leading: Icon(
                          _icon(group.value.first),
                          color: colors.primary,
                        ),
                        title: Text(
                          '${group.key} · ${group.value.length} 次',
                          style: theme.textTheme.titleSmall,
                        ),
                        subtitle: Text(UsageTotals(group.value).summary),
                        children: [
                          for (final row in group.value)
                            _CallDetails(row, tasks[row.taskId]!),
                        ],
                      ),
                    ),
                  ),
                Text(
                  '缓存命中包含在输入中，推理用量包含在输出中。重试、停止和未应用的修订也可能产生费用。',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _CallDetails extends StatelessWidget {
  const _CallDetails(this.row, this.task);
  final int task;
  final UsageRecord row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final details = [
      if (row.totalTokens != null)
        '合计 ${_number.format(row.totalTokens)} Token',
      if (row.cachedTokens != null) '缓存命中 ${_number.format(row.cachedTokens)}',
      if (row.cacheMissTokens != null)
        '未命中 ${_number.format(row.cacheMissTokens)}',
      if (row.reasoningTokens != null)
        '推理 ${_number.format(row.reasoningTokens)}',
      if (row.audioTokens != null)
        '音频 Token ${_number.format(row.audioTokens)}',
    ];
    return Column(
      children: [
        const Divider(),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '任务 $task · ${row.stage.label} · ${row.status.label}    ${DateFormat('yyyy-MM-dd HH:mm:ss').format(row.time.toLocal())}',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${row.provider.label} · ${row.model} · ${MinuteMode.parse(row.mode).label}',
              ),
              Text(
                row.summary,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.8,
                ),
              ),
              if (details.isNotEmpty) Text(details.join(' · ')),
              if (row.usageSource == UsageSource.api)
                Text(row.usageSource.label, style: theme.textTheme.bodySmall),
              if (row.price != null)
                Text(row.price!.label, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }
}

/// Only called after a successful generation or transcription has been saved.
/// One card combines the onboarding tip and this task's usage.
void showTaskNotice(
  BuildContext context,
  Meeting meeting,
  MinuteMode mode,
  List<UsageRecord> calls,
  bool transcriptionOnly,
  bool hint, {
  required VoidCallback openSettings,
}) {
  if (transcriptionOnly && meeting.transcribedLocally && calls.isEmpty) {
    toast(context, '离线转写完成，请核对逐字稿和发言人');
    return;
  }
  final messenger = ScaffoldMessenger.of(context);
  final theme = Theme.of(context);
  final buttonStyle = TextButton.styleFrom(
    foregroundColor: theme.colorScheme.inversePrimary,
    visualDensity: VisualDensity.compact,
  );
  void dismiss() => messenger.hideCurrentSnackBar();
  final totals = UsageTotals(calls);
  final summary = calls.length == 1 ? calls.single.summary : totals.summary;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        width: MediaQuery.sizeOf(context).width > 640 ? 560 : null,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: hint ? 18 : 7),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .45,
          ),
          child: SingleChildScrollView(
            primary: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  transcriptionOnly ? '转写完成' : '纪要生成完成',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (summary.isNotEmpty) Text(summary),
                if (hint) ...[
                  const SizedBox(height: 6),
                  Text(
                    mode == MinuteMode.markdown
                        ? '想让纪要更符合你的习惯？在纪要设置里修改系统提示词，自定义内容和格式。'
                        : '想自定义纪要的内容和格式？试试自由 Markdown，在纪要设置里编写自己的提示词。',
                  ),
                ],
                Wrap(
                  spacing: 6,
                  children: [
                    TextButton(
                      style: buttonStyle,
                      onPressed: () {
                        dismiss();
                        if (context.mounted &&
                            store.meetings.contains(meeting)) {
                          showUsageDetails(context, meeting);
                        }
                      },
                      child: const Text('用量明细'),
                    ),
                    if (hint)
                      TextButton(
                        style: buttonStyle,
                        onPressed: () {
                          dismiss();
                          openSettings();
                        },
                        child: const Text('前往纪要设置'),
                      ),
                    TextButton(
                      style: buttonStyle,
                      onPressed: dismiss,
                      child: const Text('知道了'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
}
