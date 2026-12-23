import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/ai/catalog.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/platforms/legacy_web.dart';

void main() {
  final samples =
      jsonDecode(File('web/demo/samples.json').readAsStringSync()) as List;
  final sample = samples.first as Map<String, dynamic>;

  test(
    'all five sample meetings round-trip, with evidence and speaker names',
    () {
      expect(samples.length, 5);
      for (final item in samples) {
        final m = legacyMeeting(item);
        expect(m.status, 'ready');
        expect(m.segments.length, item['rows'].length);
        expect(
          m.display(m.segments.first.speaker),
          item['rows'].first['speaker'],
        );
        expect(
          Meeting.fromJson(
            jsonDecode(jsonEncode(m.toJson())),
            'audio',
          ).toJson(),
          m.toJson(),
        );
        expect(legacyMeeting(item).toJson(), m.toJson());
      }
      final m = legacyMeeting(sample);
      expect(m.markdown, contains(durationLabel(m.segments[3].start)));
      expect(m.markdown, contains('负责人 陈雨桐'));
      expect(m.ms, 141520);
      expect(m.marks, [31910, 100520]);
    },
  );

  test('preserves notes, star, completion, owner and missing end times', () {
    final m = legacyMeeting({
      ...sample,
      'notes': '私人笔记',
      'star': true,
      'tasks': [
        {
          'text': '校对',
          'ref': null,
          'done': true,
          'owner': '外部联络人',
          'due': '周一',
        },
      ],
      'rows': [
        {'speaker': '甲', 'start': 0, 'end': 0, 'text': '第一句'},
        {'speaker': '乙', 'start': 3.4, 'text': '第二句'},
      ],
    });
    expect(m.notes, '私人笔记');
    expect(m.favorite, isTrue);
    expect(m.segments.first.end, 3400);
    expect(m.segments.last.end, m.ms);
    expect(m.markdown, contains('- [x] 校对（负责人 外部联络人，期限 周一）'));
  });

  test(
    'reuses the original Filetrans task without initiating a new upload',
    () {
      final m = legacyMeeting({
        ...sample,
        'rows': [],
        'summary': '',
        'decisions': [],
        'tasks': [],
        'task': 'submitted-1',
      });
      expect(m.transcriptionComplete, isFalse);
      expect(m.checkpoint['taskId'], 'submitted-1');
      expect(m.checkpoint['asrModel'], ModelCatalog.filetransAsr);
      expect(m.status, 'failed');
    },
  );

  test('rejects invalid or reserved ids before staging any files', () {
    for (final id in ['../escape', '_settings', '_voices', '']) {
      expect(() => legacyMeeting({...sample, 'id': id}), throwsFormatException);
    }
  });
}
