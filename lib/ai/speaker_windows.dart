import '../models.dart';

/// Assign one display number to each distinct speaker label in this task.
/// Earlier 1.0.0 labels are reserved, never used to infer identities.
List<Segment> speakerTurns({
  required List<Segment> previous,
  required List<Map<String, dynamic>> turns,
  required int origin,
  required int limit,
}) {
  final usedIds = previous.map((s) => s.id).toSet();
  final known = previous.map((s) => s.speaker).toSet();
  final mapped = <String, String>{};
  final candidates = <Segment>[];
  for (final row in turns) {
    final label = row['speaker'] as String;
    final at = (origin + (row['start'] as int)).clamp(origin, limit);
    final end = (origin + (row['end'] as int)).clamp(origin, limit);
    final text = (row['text'] as String).trim();
    if (text.isEmpty || end <= at) continue;
    var id = 't$at';
    var n = 0;
    while (!usedIds.add(id)) {
      id = 't${at}_${++n}';
    }
    candidates.add(
      Segment(
        id: id,
        start: at,
        end: end,
        speaker: label,
        overlap: label == 'overlap',
        raw: text,
        text: text,
      ),
    );
  }
  var sequence = 1;
  String fresh() {
    while (known.contains('S$sequence')) {
      sequence++;
    }
    final value = 'S${sequence++}';
    known.add(value);
    return value;
  }

  final active = <Segment>[];
  candidates.sort((a, b) => a.start.compareTo(b.start));
  for (final segment in candidates) {
    if (segment.speaker != 'unknown' && segment.speaker != 'overlap') {
      segment.speaker = mapped.putIfAbsent(segment.speaker, fresh);
    }
    active.removeWhere((s) => s.end <= segment.start);
    for (final other in active) {
      if (other.speaker != segment.speaker &&
          other.speaker != 'unknown' &&
          segment.speaker != 'unknown') {
        other.overlap = true;
        segment.overlap = true;
      }
    }
    active.add(segment);
  }
  return candidates;
}
