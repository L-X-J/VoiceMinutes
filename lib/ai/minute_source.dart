import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../models.dart';
import 'text_endpoint.dart';

Digest transcriptFingerprint(Meeting meeting) =>
    sha256.convert(utf8.encode(jsonEncode([meeting.segments, meeting.names])));

typedef MinuteRow = ({String label, String text});

List<MinuteRow> minuteRows(Meeting meeting, {bool includeId = false}) => [
  for (final s in meeting.segments)
    if (s.text.isNotEmpty || s.raw.isNotEmpty)
      (
        label: jsonEncode([
          if (includeId) s.id,
          s.start,
          s.end,
          s.speaker,
          meeting.display(s.speaker),
          if (s.overlap) '多人重叠',
        ]),
        text: s.text.isEmpty ? s.raw : s.text,
      ),
];

String minuteLine(MinuteRow row) => '${row.label} ${jsonEncode(row.text)}\n';

/// A lone ASR turn can exceed the entire window. Split at sentence ends
/// when possible, repeat metadata, and keep even whitespace and astral text.
Iterable<MinuteRow> _fit(MinuteRow row, int budget) sync* {
  final room = budget - row.label.length - 4;
  if (room < 32) throw const ProcessingFailure('发言人标签过长，请缩短名称后继续');
  var from = 0;
  while (from < row.text.length) {
    var end = min(row.text.length, from + room);
    while (true) {
      if (end < row.text.length &&
          row.text.codeUnitAt(end - 1) & 0xfc00 == 0xd800) {
        end--;
      }
      final piece = row.text.substring(from, end);
      if (jsonEncode(piece).length - 2 <= room) break;
      end = from + (end - from) ~/ 2;
    }
    if (end < row.text.length) {
      final half = from + (end - from) ~/ 2;
      final stop = row.text
          .substring(half, end)
          .lastIndexOf(RegExp(r'[。！？；!?;\n]'));
      if (stop >= 0) end = half + stop + 1;
    }
    yield (label: row.label, text: row.text.substring(from, end));
    from = end;
  }
}

List<List<MinuteRow>> packMinuteRows(List<MinuteRow> rows, int budget) {
  final groups = <List<MinuteRow>>[];
  var length = 0;
  for (final row in rows.expand((r) => _fit(r, budget))) {
    final size = minuteLine(row).length;
    if (groups.isEmpty || length + size > budget) {
      groups.add([]);
      length = 0;
    }
    groups.last.add(row);
    length += size;
  }
  return groups;
}
