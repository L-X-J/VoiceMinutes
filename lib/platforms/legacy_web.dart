import '../ai/catalog.dart';
import '../models.dart';

/// Convert the read-only VoiceMinutes-web v1 library row. Preserve ordinal
/// references even when two sentences have exactly the same timestamp.
Meeting legacyMeeting(Map<String, dynamic> item) {
  final id = item['id'] as String;
  if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id) ||
      const {'_settings', '_voices'}.contains(id)) {
    throw const FormatException('原会议编号无效');
  }
  int millis(num seconds) => (seconds * 1000).round();
  final ms = millis(item['duration']);
  if (ms <= 0) throw const FormatException('原会议时长无效');
  final m =
      Meeting(
          id: id,
          title: item['title'],
          dir: 'audio/$id',
          created: DateTime.parse(item['date']).toLocal(),
          ms: ms,
        )
        ..notes = item['notes'] ?? ''
        ..favorite = item['star'] == true
        ..archived = item['archived'] == true
        ..marks = [
          for (final mark in item['marks'] ?? []) millis(mark).clamp(0, ms),
        ];
  final speakers = <String, String>{};
  final rows = item['rows'] as List;
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    final name = row['speaker'] as String;
    final label = speakers.putIfAbsent(name, () => 'S${speakers.length + 1}');
    m.names[label] = name;
    final start = millis(row['start']).clamp(0, ms - 1);
    var end = millis(row['end'] ?? 0);
    if (end <= start) {
      end = i + 1 < rows.length ? millis(rows[i + 1]['start']) : ms;
    }
    m.segments.add(
      Segment(
        id: 't$i',
        start: start,
        end: end.clamp(start + 1, ms),
        speaker: label,
        raw: row['text'],
        text: row['text'],
      ),
    );
  }
  List<Map<String, dynamic>> points(String group) => [
    for (final point in item[group] ?? [])
      {
        'text': point['text'],
        'evidenceSegmentIds': [
          if (point['ref'] case final int ref
              when ref >= 0 && ref < rows.length)
            m.segments[ref].id,
        ],
        if (group == 'tasks') ...{
          'done': point['done'] == true,
          'dueText': point['due'] ?? '',
          if (speakers.containsKey(point['owner']))
            'ownerId': speakers[point['owner']]
          else
            'ownerName': point['owner'] ?? '',
        },
      },
  ];
  final decisions = points('decisions');
  final actions = points('tasks');
  final summary = item['summary'] as String? ?? '';
  if (summary.isNotEmpty || decisions.isNotEmpty || actions.isNotEmpty) {
    m.markdown = legacyMarkdown(m, {
      'summary': summary,
      'decisions': decisions,
      'actions': actions,
    });
    m.status = 'ready';
    m.progress = 1;
  } else if (rows.isNotEmpty) {
    m.status = 'transcribed';
    m.progress = .71;
  }
  if (rows.isEmpty && item['task'] != null) {
    final task = item['task'] as String;
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,160}$').hasMatch(task)) {
      throw const FormatException('原云端任务编号无效');
    }
    m.checkpoint = {'taskId': task, 'asrModel': ModelCatalog.filetransAsr};
    m.status = 'failed';
    m.error = '已保留原转写任务，请使用原业务空间继续查询';
  }
  return m;
}
