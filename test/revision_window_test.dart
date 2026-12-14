import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/markdown_reader.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/revision.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/ui/desktop_window.dart';
import 'package:voiceminutes/ui/split_view.dart';
import 'package:voiceminutes/vault.dart';

class _Vault extends Fake implements Vault {
  @override
  Future<void> replace(Map<String, String> records) async {}
}

void main() {
  late Meeting meeting;
  late List<String> requests;
  final window = find.byKey(const ValueKey('revision-window'));
  final input = find.byType(TextField);
  final document = find.byType(SafeMarkdown);
  const desktop = Size(1440, 900);
  const phone = Size(360, 800);
  const table = '| 事项 | 期限 |\n| --- | --- |\n| 合成数据 | 周三 |';

  setUp(() {
    store.db = _Vault();
    meeting = Meeting(id: 'synthetic', title: '产品例会', dir: 'unused')
      ..markdown = '# 原稿\n\n$table'
      ..segments = [
        Segment(id: 's1', start: 1100, end: 3000, speaker: 'S1', raw: '核对'),
      ]
      ..minutes = {
        'summary': '原始摘要',
        'actions': [
          {
            'text': '复核数据',
            'evidenceSegmentIds': ['s1'],
            'ownerId': 'S1',
            'dueText': '周二',
            'done': true,
          },
        ],
      };
    store.meetings
      ..clear()
      ..add(meeting);
    requests = [];
  });
  tearDown(() => store.meetings.clear());

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester t, {
    Size size = desktop,
    MinuteMode mode = MinuteMode.structured,
    double scale = 1,
    Future<String> Function(int turn)? reply,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark().copyWith(platform: TargetPlatform.linux),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showWorkspaceWindow(
                context,
                WorkspaceView.revision,
                meeting: meeting,
                mode: mode,
                child: RevisionPage(
                  meeting: meeting,
                  mode: mode,
                  respond: (messages) async {
                    requests.add(
                      jsonDecode(messages.last['content']!)['request']
                          as String,
                    );
                    if (reply != null) return reply(requests.length);
                    if (mode == MinuteMode.markdown) {
                      return '# 第 ${requests.length} 轮\n\n$table';
                    }
                    return jsonEncode({
                      'answer': '已核对。',
                      'changes': [
                        {
                          'section': 'actions',
                          'op': 'edit',
                          'index': 0,
                          'ownerId': '',
                          'dueText': '',
                          'text': '复核新数据',
                        },
                      ],
                    });
                  },
                ),
              ),
              child: const Text('会议工作区'),
            ),
          ),
        ),
      ),
    );
    await tap(t, find.text('会议工作区'));
  }

  testWidgets(
    'workspace, independent panes, original, preview and protected exit',
    (t) async {
      await open(t);
      expect(window, findsOneWidget);
      expect(t.widget<TextField>(input).focusNode!.hasFocus, isTrue);
      expect(find.text('会议工作区'), findsOneWidget);
      expect(t.getCenter(window), const Offset(720, 450));
      expect(t.getSize(window).width, lessThanOrEqualTo(1440 * .94));
      expect(t.getSize(window).height, lessThanOrEqualTo(900 * .9));
      expect(find.text('复核数据'), findsOneWidget);
      expect(find.textContaining('原音 00:01'), findsOneWidget);
      final grip = find.bySemanticsLabel('调整修订预览宽度');
      final before = t.getCenter(grip);
      await t.drag(grip, const Offset(-70, 0));
      await t.pumpAndSettle();
      expect(t.getCenter(grip).dx, lessThan(before.dx));
      await t.enterText(input, '修订待办');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(requests, isEmpty);
      await tap(t, find.text('同意并发送'));
      expect(requests, ['修订待办']);
      expect(find.text('复核新数据'), findsOneWidget);
      await tap(t, find.text('修订前'));
      expect(find.text('复核数据'), findsOneWidget);
      expect(meeting.revisions, isEmpty);
      await tap(t, find.text('修订后'));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('离开对话？'), findsOneWidget);
      await tap(t, find.text('取消').last);
      await tap(t, find.text('应用修订'));
      expect(meeting.revisions, isEmpty);
      await tap(t, find.text('确认应用'));
      expect(window, findsNothing);
      expect(find.text('会议工作区'), findsOneWidget);
      final action = meeting.minutes['actions'].first as Map;
      expect(action['text'], '复核新数据');
      expect(action['evidenceSegmentIds'], ['s1']);
      expect(action['done'], isTrue);
      expect(
        meeting.revisions.single['minutes']['actions'].first['text'],
        '复核数据',
      );
    },
  );

  testWidgets(
    'IME, multiline input and unsent work survive resize, back and close',
    (t) async {
      await open(t, size: phone, scale: 1.6);
      expect(window, findsNothing);
      expect(find.byType(SplitView), findsNothing);
      expect(
        t.getSize(
          find
              .descendant(
                of: find.byType(RevisionPage),
                matching: find.byType(Scaffold),
              )
              .first,
        ),
        phone,
      );
      await t.enterText(input, 'zheng');
      t.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'zheng',
          selection: TextSelection.collapsed(offset: 5),
          composing: TextRange(start: 0, end: 5),
        ),
      );
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.text('发送至纪要模型？'), findsNothing);
      await t.enterText(input, '整理');
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pumpAndSettle();
      expect(find.text('发送至纪要模型？'), findsNothing);
      const request = '整理\n补充时间';
      await t.enterText(input, request);
      for (final size in [
        desktop,
        const Size(900, 480),
        phone,
        const Size(768, 1024),
        const Size(1024, 768),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(t.widget<TextField>(input).controller!.text, request);
      }
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await tap(t, find.text('取消').last);
      await tap(t, find.byTooltip('关闭AI 对话修订'));
      await tap(t, find.text('离开'));
      expect(window, findsNothing);
      expect(requests, isEmpty);
      expect(meeting.revisions, isEmpty);
    },
  );

  testWidgets(
    'desktop Markdown turns, full-screen comparison and undo preserve original',
    (t) async {
      await open(t, mode: MinuteMode.markdown);
      expect(t.widget<SafeMarkdown>(document).source, meeting.markdown);
      for (var n = 1; n <= 3; n++) {
        await t.enterText(input, '第 $n 轮修订');
        await tap(t, find.byTooltip('发送'));
        if (n == 1) await tap(t, find.text('同意并发送'));
        expect(t.widget<SafeMarkdown>(document).source, startsWith('# 第 $n 轮'));
      }
      await tap(t, find.text('最初版本'));
      expect(t.widget<SafeMarkdown>(document).source, meeting.markdown);
      await tap(t, find.text('修订前'));
      expect(t.widget<SafeMarkdown>(document).source, startsWith('# 第 2 轮'));
      await tap(t, find.text('修订后'));
      await tap(t, find.byTooltip('源码'));
      expect(find.textContaining('# 第 3 轮'), findsOneWidget);
      t.view.physicalSize = phone;
      await t.pumpAndSettle();
      expect(window, findsNothing);
      expect(t.widget<SafeMarkdown>(document).source, startsWith('# 第 3 轮'));
      await tap(t, find.byTooltip('撤销上轮'));
      expect(t.widget<SafeMarkdown>(document).source, startsWith('# 第 2 轮'));
      t.view.physicalSize = desktop;
      await t.pumpAndSettle();
      expect(t.widget<TextField>(input).controller!.text, '第 3 轮修订');
      await tap(t, find.text('取消'));
      await tap(t, find.text('离开'));
      expect(meeting.markdown, startsWith('# 原稿'));
      expect(meeting.markdownRevisions, isEmpty);
      expect(requests, hasLength(3));
    },
  );

  testWidgets(
    'long document and conversation scroll independently at larger scale',
    (t) async {
      final longMarkdown = List.generate(
        40,
        (i) => '## 核对任务 $i\n\n$table',
      ).join('\n\n');
      await open(
        t,
        size: const Size(1024, 768),
        mode: MinuteMode.markdown,
        scale: 1.6,
        reply: (turn) async => longMarkdown,
      );
      await t.enterText(input, '逐项整理。' * 90);
      await tap(t, find.byTooltip('发送'));
      await tap(t, find.text('同意并发送'));
      final panes = find.descendant(
        of: find.byType(SplitView),
        matching: find.byType(ListView),
      );
      expect(panes, findsNWidgets(2));
      final chat = t.widget<ListView>(panes.last).controller!;
      final previous = chat.offset;
      expect(previous, greaterThan(0));
      await t.drag(panes.first, const Offset(0, -380));
      await t.pumpAndSettle();
      expect(chat.offset, previous);
      t.view.physicalSize = const Size(900, 480);
      await t.pumpAndSettle();
      expect(find.byTooltip('发送').hitTestable(), findsOneWidget);
      expect(find.text('应用修订').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('stopping a request and retrying ignores the late reply', (
    t,
  ) async {
    final pending = Completer<String>();
    await open(
      t,
      mode: MinuteMode.markdown,
      reply: (turn) async {
        if (turn == 1) return pending.future;
        return '# 重试结果';
      },
    );
    await t.enterText(input, '生成表格');
    await tap(t, find.byTooltip('发送'));
    await t.tap(find.text('同意并发送'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byTooltip('停止修订'), findsOneWidget);
    await t.tap(find.byTooltip('停止修订'));
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('重试'));
    pending.complete('# 迟到的内容');
    await t.pumpAndSettle();
    expect(t.widget<SafeMarkdown>(document).source, '# 重试结果');
    expect(requests, ['生成表格', '生成表格']);
    expect(meeting.markdownRevisions, isEmpty);
  });
}
