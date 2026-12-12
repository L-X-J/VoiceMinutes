import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/revision_plan.dart';
import 'package:voiceminutes/ai/text_endpoint.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/revision.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  int saves = 0;
  @override
  Future<void> replace(Map<String, String> records) async {
    saves++;
  }
}

Map<String, dynamic> change(
  String op,
  int i,
  String text, {
  String section = 'actions',
  String owner = '',
  String due = '',
}) => {
  'section': section,
  'op': op,
  'index': i,
  'text': text,
  'ownerId': owner,
  'dueText': due,
};
String reply(List<Map> edits) =>
    jsonEncode({'answer': '请核对这份调整。', 'changes': edits});

void main() {
  late Meeting m;
  setUp(() {
    m = Meeting(id: 'a', title: '本机会议名称', dir: 'unused')
      ..names = {'S1': '本机映射'}
      ..segments = [
        Segment(id: 'abc', start: 1, end: 3, speaker: 'S1', text: '逐字稿原文'),
      ]
      ..minutes = {
        'summary': '摘要原文',
        'actions': [
          {
            'text': '准备图纸',
            'evidenceSegmentIds': ['abc'],
            'ownerName': '本机负责人',
            'done': true,
            'dueText': '周一',
          },
          {'text': '复核数字', 'ownerId': 'S1', 'evidenceSegmentIds': []},
          {'text': '复查设计', 'evidenceSegmentIds': []},
        ],
      };
  });
  test('only minutes and pseudonymous IDs are sent for revision', () {
    final input = jsonEncode(revisionInput(m, m.minutes, '更新期限'));
    expect(input, contains('S1'));
    expect(input, contains('更新期限'));
    for (final item in ['逐字稿原文', '本机', 'abc', 'evidenceSegmentIds', 'unused']) {
      expect(input, isNot(contains(item)));
    }
  });
  test(
    'edits are atomic and preserve attribution, completion and citations',
    () {
      final result = applyRevision(
        m,
        m.minutes,
        reply([
          change('edit', 0, '审核图纸', due: '周三'),
          change('remove', 1, ''),
          change('edit', 2, '更新设计', owner: 'S1'),
          change('add', -1, '准备图片'),
        ]),
      );
      expect(result.previews.length, 4);
      final actions = result.draft['actions'] as List;
      expect(actions.map((e) => e['text']), ['审核图纸', '更新设计', '准备图片']);
      expect(actions[0]['done'], true);
      expect(actions[0]['ownerName'], '本机负责人');
      expect(actions[0]['dueText'], '周三');
      expect(actions[0]['evidenceSegmentIds'], ['abc']);
      expect(actions[1]['ownerId'], 'S1');
      expect(actions[2]['evidenceSegmentIds'], isEmpty);
      expect(m.minutes['actions'][0]['text'], '准备图纸');
    },
  );
  test(
    'stale indices, injected fields and hallucinated speakers fail closed',
    () {
      final before = jsonEncode(m.minutes);
      for (final invalid in [
        change('edit', 99, '不允许'),
        change('edit', 1, '不允许', owner: 'S7'),
        change('edit', 0, '不允许'),
        {...change('edit', 1, '不允许'), 'done': true},
        {
          ...change('edit', 1, '不允许'),
          'evidenceSegmentIds': ['invented'],
        },
        change('edit', 0, '不允许', section: 'checkpoint'),
      ]) {
        expect(
          () => applyRevision(
            m,
            m.minutes,
            reply([change('edit', 0, '草稿'), invalid]),
          ),
          throwsA(isA<ProcessingFailure>()),
        );
        expect(jsonEncode(m.minutes), before);
      }
    },
  );
  testWidgets(
    'a second turn builds on an uncommitted draft, undo then confirm writes once',
    (t) async {
      final db = _Memory();
      store.db = db;
      store.meetings
        ..clear()
        ..add(m);
      int calls = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => RevisionPage(
                      meeting: m,
                      respond: (messages) async {
                        calls++;
                        if (calls == 2) {
                          expect(messages.map((e) => e['role']), [
                            'user',
                            'assistant',
                            'user',
                          ]);
                          expect(messages.last['content'], contains('概述草稿'));
                          return reply([
                            change('edit', 0, '更新的草稿', section: 'summary'),
                          ]);
                        }
                        return reply([
                          change('edit', 0, '概述草稿', section: 'summary'),
                        ]);
                      },
                    ),
                  ),
                ),
                child: const Text('进入'),
              ),
            ),
          ),
        ),
      );
      Future<void> press(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await press(find.text('进入'));
      await t.enterText(find.byType(TextField), '修改概述');
      await press(find.byTooltip('发送'));
      expect(calls, 0);
      await press(find.text('同意并发送'));
      expect(find.text('概述草稿'), findsOneWidget);
      expect(db.saves, 0);
      await t.enterText(find.byType(TextField), '再短一点');
      await press(find.byTooltip('发送'));
      expect(find.text('更新的草稿'), findsOneWidget);
      await press(find.byTooltip('撤销上轮'));
      expect(m.minutes['summary'], '摘要原文');
      await press(find.text('应用修订'));
      expect(db.saves, 0);
      await press(find.text('确认应用'));
      expect(db.saves, 1);
      expect(m.minutes['summary'], '概述草稿');
      expect(find.text('进入'), findsOneWidget);
    },
  );
}
