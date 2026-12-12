import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/ai/minute_schema.dart';
import 'package:voiceminutes/ai/minutes.dart';
import 'package:voiceminutes/models.dart';

typedef _Respond = Json Function(MinuteSchema type, Json input, String task);

class _Cloud extends Bailian {
  _Cloud(this.respond, {String model = 'qwen-plus'})
    : super(
        'test',
        '',
        textModel: model,
        client: MockClient((_) async => throw StateError('Unexpected HTTP')),
      );

  final _Respond respond;
  final calls = <MinuteSchema>[];

  @override
  Future<String> json(
    String task,
    Object data, {
    Json? schema,
    String? name,
  }) async {
    final type = MinuteSchema.values.singleWhere((s) => s.schemaName == name);
    expect(schema, type.schema);
    calls.add(type);
    return jsonEncode(respond(type, data as Json, task));
  }
}

Json _valid(MinuteSchema type) => switch (type) {
  MinuteSchema.proofread => {'edits': []},
  MinuteSchema.decisions => {'decisions': [], 'proposals': []},
  MinuteSchema.actions => {'actions': []},
  MinuteSchema.verify || MinuteSchema.merge => {
    'summary': '例行讨论',
    'speakerSummaries': [],
    'decisions': [],
    'proposals': [],
    'actions': [],
    'uncertainties': [],
  },
};

void _checkClosed(Json node) {
  switch (node['type']) {
    case 'object':
      final props = node['properties'] as Json;
      expect(node['additionalProperties'], isFalse);
      expect(node['required'], unorderedEquals(props.keys));
      for (final value in props.values) {
        _checkClosed(value);
      }
    case 'array':
      _checkClosed(node['items']);
    case 'string':
      return;
    default:
      fail('Unexpected schema node: $node');
  }
}

Segment _source({String id = '17', String raw = '我负责预算，周五提交。'}) =>
    Segment(id: id, start: 0, end: 1000, speaker: 'S1', raw: raw, text: raw);

Future<Json> _run(_Cloud cloud, List<Segment> source, [Json? memo]) =>
    MinuteProcessor(cloud, memo ?? {}, (_, _) async {}).generate(source);

void main() {
  test('every stage has a closed schema with all fields required', () {
    for (final stage in MinuteSchema.values) {
      final schema = stage.schema;
      _checkClosed(schema);
      expect(schema['required'], unorderedEquals(_valid(stage).keys));
    }
    final action =
        MinuteSchema.actions.schema['properties']['actions']['items'];
    expect(
      action['required'],
      unorderedEquals(['text', 'ownerId', 'dueText', 'evidenceSegmentIds']),
    );
    expect(
      action['properties']['evidenceSegmentIds']['items']['type'],
      'string',
    );
  });

  test(
    'legacy numeric IDs and snake_case still require real evidence',
    () async {
      final cloud = _Cloud((type, data, task) {
        if (type == MinuteSchema.proofread) {
          return {
            'edits': [
              {'segment_id': 17, 'text': '我负责预算，周四提交。'},
            ],
          };
        }
        if (type != MinuteSchema.verify) return _valid(type);
        expect(data['edits'], isEmpty); // protected deadline
        return _valid(type)
          ..remove('speakerSummaries')
          ..['speaker_summaries'] = [
            {
              'text': '预算',
              'owner_id': 'S1',
              'evidence_segment_ids': [17],
            },
          ]
          ..['actions'] = [
            {
              'text': '负责预算',
              'owner_id': 'S1',
              'due_text': '周五',
              'evidence_segment_ids': [17],
            },
            {
              'text': '提交预算',
              'ownerId': '',
              'dueText': '',
              'evidenceSegmentIds': ['17'],
            },
            {
              'text': '冒充引用',
              'evidenceSegmentIds': [0],
            },
          ];
      });
      final result = await _run(cloud, [_source()]);
      expect(result['speakerSummaries'].single['ownerId'], 'S1');
      expect(result['actions'], hasLength(2));
      expect(result['actions'].first['ownerId'], 'S1');
      expect(result['actions'].first['dueText'], '周五');
      expect(result['actions'].first['evidenceSegmentIds'], ['17']);
      expect(result['actions'].last['ownerId'], isNull);
      expect(result['actions'].last['dueText'], isNull);
      expect(cloud.calls, hasLength(4));
    },
  );

  test(
    'incomplete minutes fail after one repair and resume from validated work',
    () async {
      final memo = <String, dynamic>{};
      final source = [_source()];
      var failures = 0;
      final bad = _Cloud((type, data, task) {
        if (type != MinuteSchema.verify) return _valid(type);
        if (++failures == 1) throw const OutputTruncated();
        expect(task, contains('保留全部数组'));
        return _valid(type)..remove('proposals');
      });
      await expectLater(
        _run(bad, source, memo),
        throwsA(isA<ProcessingFailure>()),
      );
      expect(failures, 2);
      expect(memo, hasLength(3));
      final restored = jsonDecode(jsonEncode(memo)) as Json;
      final retry = _Cloud((type, data, task) => _valid(type));
      expect((await _run(retry, source, restored))['summary'], '例行讨论');
      expect(retry.calls, [MinuteSchema.verify]);
      final changed = _Cloud(
        (type, data, task) => _valid(type),
        model: 'qwen-flash',
      );
      await _run(changed, source, restored);
      expect(changed.calls, hasLength(4));
    },
  );

  test(
    'transport failures do not repeat a potentially billed request',
    () async {
      final cloud = _Cloud(
        (type, data, task) => throw const ProcessingFailure('连接中断'),
      );
      await expectLater(
        _run(cloud, [_source()]),
        throwsA(isA<ProcessingFailure>()),
      );
      expect(cloud.calls, [MinuteSchema.proofread]);
    },
  );

  test('a long edited turn splits safely and merged citations use the true source ID', () async {
    final original = _source(id: 't0');
    final text = '${'议' * 3599}😀${'安排后续会议。' * 1400}';
    original.text = text;
    final submitted = <String>[];
    final cloud = _Cloud((type, data, task) {
      final utterances = (data['transcript'] as List).cast<Json>();
      final ids = utterances.map((e) => e['id'] as String).toList();
      if (type == MinuteSchema.proofread) {
        final parts = utterances.map((e) => e['text'] as String);
        expect(parts.join().length, lessThanOrEqualTo(3600));
        expect(utf8.decode(utf8.encode(parts.join())), parts.join());
        submitted.addAll(parts);
      }
      if (type == MinuteSchema.verify || type == MinuteSchema.merge) {
        expect(ids, isNotEmpty);
        return _valid(type)
          ..['proposals'] = [
            {'text': '安排后续会议', 'evidenceSegmentIds': ids.take(4).toList()},
          ];
      }
      return _valid(type);
    });
    final output = await _run(cloud, [original]);
    expect(submitted.join(), text);
    expect(original.text, text);
    expect(original.raw, '我负责预算，周五提交。');
    expect(output['proposals'].single['evidenceSegmentIds'], ['t0']);
    expect(jsonEncode(output), isNot(contains('_part')));
    expect(cloud.calls, contains(MinuteSchema.merge));
  });
}
