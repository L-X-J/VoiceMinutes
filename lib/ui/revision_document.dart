part of '../revision.dart';

/// Version zero always points to the immutable original, even if a second
/// editor changes the meeting while a request is in flight.
class _RevisionDocument extends StatelessWidget {
  const _RevisionDocument({
    required this.meeting,
    required this.version,
    required this.total,
    required this.source,
    required this.live,
    required this.onSelect,
    required this.onToggleSource,
    required this.body,
  });

  final Meeting meeting;
  final int version, total;
  final bool source, live;
  final ValueChanged<int> onSelect;
  final VoidCallback onToggleSource;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final versions = {
      if (total > 1) 0: '最初版本',
      if (version > 0 && version < total - 1) version: '第 $version 轮',
      if (total > 0) total - 1: '修订前',
      if (total > 0) total: '修订后',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      live
                          ? '正在修订 · 临时预览'
                          : total == 0
                          ? '当前纪要'
                          : version == 0
                          ? '最初版本'
                          : '修订预览 · 第 $version 轮',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      meeting.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              if (!live)
                IconButton(
                  tooltip: source ? '预览' : '源码',
                  onPressed: onToggleSource,
                  icon: Icon(
                    source ? Icons.visibility_outlined : Icons.code_rounded,
                  ),
                ),
            ],
          ),
        ),
        if (!live && total > 0)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 10),
            child: Row(
              children: [
                for (final entry in versions.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(entry.value),
                      selected: entry.key == version,
                      onSelected: (_) => onSelect(entry.key),
                    ),
                  ),
              ],
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: SizedBox(width: double.infinity, child: body),
        ),
      ],
    );
  }
}
