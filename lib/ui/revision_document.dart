part of '../revision.dart';

/// Version zero always points to the immutable original, even if a second
/// editor changes the meeting while a request is in flight.
class _RevisionDocument extends StatelessWidget {
  const _RevisionDocument({
    required this.meeting,
    required this.mode,
    required this.version,
    required this.total,
    required this.source,
    required this.live,
    required this.onSelect,
    required this.onToggleSource,
    required this.body,
  });

  final Meeting meeting;
  final MinuteMode mode;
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
                          ? '当前纪要 · ${mode.label}'
                          : version == 0
                          ? '最初版本 · ${mode.label}'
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
              if (!live && mode == MinuteMode.markdown)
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

class _StructuredDocument extends StatelessWidget {
  const _StructuredDocument(this.meeting, this.document);
  final Meeting meeting;
  final Map<String, dynamic> document;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final body = theme.textTheme.bodyLarge?.copyWith(height: 1.65);
    final times = {for (final s in meeting.segments) s.id: s.start};
    Widget heading(String title) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 8),
      child: Text(
        title,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.bold,
        ),
      ),
    );
    Widget item(String section, Map row) {
      final id = row['ownerId'];
      final owner = id is String && id.isNotEmpty
          ? meeting.display(id)
          : row['ownerName'];
      final due = row['dueText'];
      final refs = row['evidenceSegmentIds'];
      final points = refs is List
          ? (refs.map((ref) => times[ref]).whereType<int>().toSet().toList()
              ..sort())
          : const <int>[];
      final metadata = [
        if (owner is String && owner.isNotEmpty) owner,
        if (due is String && due.isNotEmpty) due,
        if (points.isNotEmpty) '原音 ${points.map(durationLabel).join('、')}',
      ];
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 5, right: 10),
              child: Icon(
                section == 'actions'
                    ? (row['done'] == true
                          ? Icons.check_box_outlined
                          : Icons.check_box_outline_blank_rounded)
                    : Icons.arrow_right_rounded,
                size: 17,
                color: cs.primary,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(row['text']?.toString() ?? '', style: body),
                  if (metadata.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      metadata.join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    return SelectionArea(
      child: ListView(
        primary: false,
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        children: [
          if (document['summary'] case final String summary
              when summary.isNotEmpty) ...[
            heading('会议摘要'),
            Text(summary, style: body),
            const SizedBox(height: 10),
          ],
          for (final section in minuteSections.keys)
            if (document[section] case final List rows
                when rows.isNotEmpty) ...[
              heading(minuteSections[section]!.$1),
              for (final row in rows.whereType<Map>()) item(section, row),
            ],
        ],
      ),
    );
  }
}
