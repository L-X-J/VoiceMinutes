import 'dart:convert';

String dayOf(DateTime t) => t.toIso8601String().substring(0, 10);
String clockOf(DateTime t) => t.toIso8601String().substring(11, 16);

enum ClipAudio { retained, temporary, removed }

class VoiceClip {
  VoiceClip(
    this.id,
    this.start,
    this.ms,
    this.place, {
    this.text,
    this.failed = false,
    this.audioState = ClipAudio.retained,
  });
  final String id;
  final DateTime start;
  final int ms;
  final String? place;
  String? text;
  bool failed;
  ClipAudio audioState;
  bool get pendingRemoval =>
      audioState == ClipAudio.temporary && text != null && !failed;
  late final String day = dayOf(start);
  late final String time = clockOf(start);

  String encode() => jsonEncode({
    'start': start.toIso8601String(),
    'ms': ms,
    'place': place,
    'text': text,
    'failed': failed,
    if (audioState != ClipAudio.retained) 'audioState': audioState.name,
  });

  static bool validId(String id) => RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id);

  factory VoiceClip.restore(String id, Map<String, dynamic> data) {
    if (!validId(id)) {
      throw const FormatException('语音片段编号无效');
    }
    return VoiceClip(
      id,
      DateTime.parse(data['start']),
      data['ms'],
      data['place'],
      text: data['text'],
      failed: data['failed'] == true,
      audioState: switch (data['audioState']) {
        'temporary' => ClipAudio.temporary,
        'removed' => ClipAudio.removed,
        _ => ClipAudio.retained,
      },
    );
  }
}

// Extract verbatim sentences, keeping time anchors. No prompt or cloud call.
final _sentence = RegExp(r'(?<=[。！？!?；\n])|(?<=\.)\s+');
final _action = RegExp(
  r'待办|提醒|记得|别忘|需要|计划|负责|截止|下周|明天|安排|跟进|\b(todo|must|need to|follow up|tomorrow)\b',
  caseSensitive: false,
);
final _key = RegExp(
  r'确定|决定|结论|重要|确认|完成|结果|最终|同意|问题|目标|风险|\d|\b(agreed|decided|important|finished)\b',
  caseSensitive: false,
);

typedef _Quote = ({int rank, int hour, int index, String line});

// Avoid filling an entire summary with a single long conversation. Prefer
// high-value sentences from different hours, then restore chronological order.
String _select(List<_Quote> candidates, int limit) {
  candidates.sort(
    (a, b) => a.rank == b.rank
        ? a.index.compareTo(b.index)
        : b.rank.compareTo(a.rank),
  );
  final hours = <int>{};
  final best = <_Quote>[];
  final rest = <_Quote>[];
  for (final quote in candidates) {
    if (hours.add(quote.hour)) {
      best.add(quote);
      if (best.length == limit) break;
    } else if (rest.length < limit) {
      rest.add(quote);
    }
  }
  best.addAll(rest.take(limit - best.length));
  best.sort((a, b) => a.index.compareTo(b.index));
  return best.map((quote) => quote.line).join('\n');
}

String summarizeDay(Iterable<VoiceClip> clips) {
  final seen = <String>{};
  final points = <_Quote>[];
  final tasks = <_Quote>[];
  for (final clip in clips) {
    for (final line in (clip.text ?? '').split(_sentence)) {
      final text = line.trim();
      if (text.length < 3 || !seen.add(text)) continue;
      final rank = (_key.hasMatch(text) ? 100 : 0) + text.length.clamp(0, 45);
      final candidates = _action.hasMatch(text) ? tasks : points;
      candidates.add((
        rank: rank,
        hour: clip.start.hour,
        index: seen.length,
        line: '${clip.time}  $text',
      ));
    }
  }
  return [
    if (points.isNotEmpty) '重点摘录\n${_select(points, 6)}',
    if (tasks.isNotEmpty) '可能的待办\n${_select(tasks, 8)}',
    if (points.isEmpty && tasks.isEmpty) '暂时没有可提取的内容。',
  ].join('\n\n');
}
