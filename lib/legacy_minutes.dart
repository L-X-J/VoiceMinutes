part of 'models.dart';

/// Read the former meeting format once. Existing Markdown always wins. When
/// both documents exist, the converted copy can be opened from history.
void _readLegacyMinutes(Meeting meeting, Map<String, dynamic> row) {
  final current = row['minutes'];
  if (current is Map && current.isNotEmpty) {
    final text = legacyMarkdown(meeting, current);
    if (meeting.markdown.trim().isEmpty) {
      meeting.markdown = text;
      meeting.markdownStale = row['minutesStale'] == true;
    } else if (text.isNotEmpty && text != meeting.markdown) {
      meeting.markdownRevisions.insert(0, {
        'savedAt': DateTime.now().toUtc().toIso8601String(),
        'markdown': text,
      });
    }
  }
  // Do not truncate either existing history on import. Future edits use
  // the same ten-version window as native Markdown documents.
  for (final item in row['revisions'] ?? const []) {
    if (item case {'savedAt': String savedAt, 'minutes': Map old}) {
      final text = legacyMarkdown(meeting, old);
      if (text.isNotEmpty) {
        meeting.markdownRevisions.add({
          'savedAt': DateTime.parse(savedAt).toUtc().toIso8601String(),
          'markdown': text,
        });
      }
    }
  }
}

/// Shared by the original browser importer and encrypted meetings/backups.
String legacyMarkdown(Meeting meeting, Map data) {
  // These fields were plain text. Do not turn them into links or markup.
  String plain(Object? value) =>
      (value?.toString() ?? '').trim().replaceAllMapped(
        RegExp(r'[\\\x60*_\[\]<>|~#]'),
        (match) => '\\${match[0]}',
      );
  final times = {
    for (final s in meeting.segments) s.id: durationLabel(s.start),
  };
  final summary = plain(data['summary']);
  final sections = [if (summary.isNotEmpty) '## 会议摘要\n\n$summary'];
  const labels = {
    'decisions': '已确认决议',
    'actions': '待办事项',
    'uncertainties': '待确认',
    'proposals': '讨论与提议',
    'speakerSummaries': '个人发言',
  };
  for (final section in labels.entries) {
    final rows = data[section.key];
    if (rows is! List) continue;
    final lines = <String>[];
    for (final item in rows.whereType<Map>()) {
      final text = plain(item['text']);
      if (text.isEmpty) continue;
      final id = item['ownerId'];
      final name = plain(
        id is String && id.isNotEmpty ? meeting.display(id) : item['ownerName'],
      );
      final due = plain(item['dueText']);
      final refs = item['evidenceSegmentIds'];
      final action = section.key == 'actions';
      final details = [
        if (name.isNotEmpty) action ? '负责人 $name' : name,
        if (due.isNotEmpty) '期限 $due',
        if (refs is List)
          ...refs.map((id) => times[id]).whereType<String>().toSet(),
      ];
      final status = action ? (item['done'] == true ? '[x] ' : '[ ] ') : '';
      final suffix = details.isEmpty ? '' : '（${details.join('，')}）';
      lines.add('- $status$text$suffix');
    }
    if (lines.isNotEmpty) {
      sections.add('## ${section.value}\n\n${lines.join('\n')}');
    }
  }
  return sections.join('\n\n');
}
