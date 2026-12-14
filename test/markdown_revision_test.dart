import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/markdown_reader.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/revision.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/usage.dart';
import 'package:voiceminutes/vault.dart';

class _Vault extends Fake implements Vault {
  bool fail = false;
  final writes = <Map<String, String>>[];
  @override
  Future<void> replace(Map<String, String> records) async {
    if (fail) throw StateError('disk full');
    writes.add(records);
  }
}

// Exercise the real Chat Completions parser and the editor together. The tests
// control SSE boundaries, including a response arriving after cancellation.
class _Reply {
  _Reply(this.payload);
  final Map<String, dynamic> payload;
  // The SSE parser cancels its subscription at [DONE]. Dart's default
  // cancellation Future belongs to the root zone, which a widget test clock
  // cannot advance. Complete cancellation in the test zone instead.
  final stream = StreamController<List<int>>(onCancel: () async {});

  Map get input => jsonDecode(payload['messages'].last['content']);

  void delta(String text, {bool finish = false}) {
    final frame = {
      'choices': [
        {
          'delta': {'content': text},
          if (finish) 'finish_reason': 'stop',
        },
      ],
    };
    stream.add(utf8.encode('data: ${jsonEncode(frame)}\n\n'));
    if (finish) {
      stream.add(
        utf8.encode(
          'data: {"choices":[],"usage":{"prompt_tokens":121,"completion_tokens":33,"total_tokens":154}}\n\n',
        ),
      );
      stream.add(utf8.encode('data: [DONE]\n\n'));
      stream.close();
    }
  }
}

void main() {
  const original = '## 会议内容\n\n保留讨论。\n';
  const first = '\n# 评审\n\n- [ ] 核对数据。  \n';
  late Meeting meeting;
  late _Vault vault;
  late List<_Reply> replies;

  setUp(() {
    meeting = Meeting(id: 'sample', title: '本机标题', dir: 'unused')
      ..markdown = original
      ..minutes = {'summary': '结构化私有内容'}
      ..names = {'S1': '私有姓名'}
      ..segments = [
        Segment(id: 's', start: 0, end: 900, speaker: 'S1', raw: '原始逐字稿'),
      ];
    replies = [];
    vault = _Vault();
    store.db = vault;
    store.markdownPrompt = '私有生成提示词';
    store.meetings
      ..clear()
      ..add(meeting);
  });

  tearDown(() {
    store.meetings.clear();
    store.markdownPrompt = defaultMarkdownPrompt;
  });

  Bailian mockModel() => Bailian(
    'test',
    '',
    client: MockClient.streaming((request, body) async {
      final reply = _Reply(jsonDecode(utf8.decode(await body.toBytes())));
      replies.add(reply);
      return http.StreamedResponse(
        reply.stream.stream,
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    }),
  );

  Future<void> settle(WidgetTester t) async {
    await t.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
  }

  Future<void> press(WidgetTester t, Finder finder) async {
    await t.ensureVisible(finder);
    await t.pump();
    await t.tap(finder);
    await settle(t);
  }

  Future<void> start(WidgetTester t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => RevisionPage(
                    meeting: meeting,
                    mode: MinuteMode.markdown,
                    createClient: mockModel,
                  ),
                ),
              ),
              child: const Text('进入'),
            ),
          ),
        ),
      ),
    );
    await press(t, find.text('进入'));
  }

  Future<_Reply> send(WidgetTester t, String command) async {
    final count = replies.length;
    await t.enterText(find.byType(TextField), command);
    await t.tap(find.byTooltip('发送'));
    if (count == 0) {
      await settle(t);
      expect(replies, isEmpty);
      await t.tap(find.text('同意并发送'));
    }
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(replies, hasLength(count + 1));
    return replies.last;
  }

  // Requests are now metered independently of the decision to apply a
  // revision. Before confirmation, each write may only append usage.
  void expectOnlyUsage() {
    expect(vault.writes, isNotEmpty);
    final expected = meeting.toJson()
      ..remove('usage')
      ..['markdown'] = original;
    for (final records in vault.writes) {
      final row = jsonDecode(records[meeting.id]!) as Map;
      final usage = row.remove('usage') as List;
      expect(usage, isNotEmpty);
      expect(row, expected);
      expect(jsonEncode(usage), isNot(contains('私有生成提示词')));
    }
  }

  Future<void> apply(WidgetTester t) async {
    await press(t, find.text('应用修订'));
    expectOnlyUsage();
    await press(t, find.text('确认应用'));
  }

  testWidgets(
    'Markdown streams to a temporary preview, compares drafts, undoes and commits once',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 800);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await start(t);
      final one = await send(t, '精简这份文档');
      expect(one.payload['stream'], isTrue);
      expect(one.payload.containsKey('response_format'), isFalse);
      expect(one.payload['messages'], hasLength(2));
      expect(one.input, {
        'draft': original,
        'recentRequests': [],
        'request': '精简这份文档',
      });
      for (final secret in [
        '本机标题',
        '结构化私有内容',
        '私有姓名',
        '原始逐字稿',
        '私有生成提示词',
        'JSON Schema',
      ]) {
        expect(jsonEncode(one.payload), isNot(contains(secret)));
      }
      one.delta(first.substring(0, 5));
      await t.pump();
      expect(find.text(first.substring(0, 5)), findsOneWidget);
      expect(find.text('修订后'), findsNothing);
      expect(meeting.markdown, original);
      one.delta(first.substring(5), finish: true);
      await settle(t);
      expect(find.byTooltip('停止修订'), findsNothing);
      expect(t.widget<SafeMarkdown>(find.byType(SafeMarkdown)).source, first);
      await press(t, find.text('修订前'));
      expect(
        t.widget<SafeMarkdown>(find.byType(SafeMarkdown)).source,
        original,
      );
      await press(t, find.text('修订后'));
      await press(t, find.text('源码'));
      expect(find.text(first), findsOneWidget);
      final two = await send(t, '再做成表格');
      expect(two.input, {
        'draft': first,
        'recentRequests': ['精简这份文档'],
        'request': '再做成表格',
      });
      two.delta('|任务|\n|---|\n|测试|', finish: true);
      await settle(t);
      expect(find.text('最初版本'), findsOneWidget);
      await press(t, find.byTooltip('撤销上轮'));
      expect(meeting.markdown, original);
      await apply(t);
      expect(meeting.markdown, first);
      expect(meeting.markdownRevisions.single['markdown'], original);
      expect(meeting.revisions, isEmpty);
      expect(meeting.minutes['summary'], '结构化私有内容');
      expect(meeting.segments.single.raw, '原始逐字稿');
      expect(meeting.minuteMode, MinuteMode.structured);
      expect(vault.writes, hasLength(3));
      expect(vault.writes.last[meeting.id], isNot(contains('精简这份文档')));
      expect(meeting.usage, hasLength(2));
      for (final call in meeting.usage) {
        expect(call.mode, 'markdown');
        expect(call.stage, UsageStage.revision);
        expect(call.inputTokens, 121);
        expect(call.outputTokens, 33);
        expect(call.totalTokens, 154);
      }
      expect(find.text('进入'), findsOneWidget);
    },
  );

  testWidgets(
    'interruption, empty output and late completion cannot replace a good draft',
    (t) async {
      await start(t);
      (await send(t, '第一轮')).delta(first, finish: true);
      await settle(t);
      final interrupted = await send(t, '中断');
      interrupted.delta('# 不完整');
      await interrupted.stream.close();
      await settle(t);
      expect(find.textContaining('中断，'), findsOneWidget);
      expect(find.text('# 不完整'), findsNothing);
      (await send(t, '空白')).delta('  \n ', finish: true);
      await settle(t);
      expect(find.textContaining('未返回完整正文'), findsOneWidget);
      final stopped = await send(t, '停止');
      await press(t, find.byTooltip('停止修订'));
      final retry = await send(t, '重试');
      stopped.delta('# 迟到的结果', finish: true);
      await t.pump();
      expect(find.byTooltip('停止修订'), findsOneWidget);
      expect(retry.input['draft'], first);
      expect(retry.input['recentRequests'], ['第一轮']);
      retry.delta('# 重试成功', finish: true);
      await settle(t);
      expectOnlyUsage();
      expect(meeting.markdownRevisions, isEmpty);
      await apply(t);
      expect(meeting.markdown, '# 重试成功');
      expect(meeting.markdownRevisions.single['markdown'], original);
    },
  );

  testWidgets(
    'save failure rolls back, stale draft cannot overwrite a separate edit',
    (t) async {
      await start(t);
      (await send(t, '精简')).delta(first, finish: true);
      await settle(t);
      vault.fail = true;
      await apply(t);
      expect(meeting.markdown, original);
      expect(meeting.markdownRevisions, isEmpty);
      expect(find.textContaining('无法保存'), findsOneWidget);
      vault.fail = false;
      meeting.markdown = '在别处更新';
      await apply(t);
      expect(find.textContaining('已在其他位置更新'), findsOneWidget);
      expect(meeting.markdown, '在别处更新');
      expectOnlyUsage();
      await t.pageBack();
      await settle(t);
      expect(find.text('离开对话？'), findsOneWidget);
      await press(t, find.text('取消'));
      expect(find.text('修订后'), findsOneWidget);
    },
  );
}
