import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/export_preview.dart';
import 'package:voiceminutes/exports.dart';
import 'package:voiceminutes/models.dart';

Meeting _meeting() =>
    Meeting(
        id: 'private-id',
        title: '内部报告',
        dir: 'never-share',
        ms: 121000,
        created: DateTime(2026, 6, 4),
      )
      ..notes = '仅个人可见的笔记'
      ..tags = ['仅供组内']
      ..marks = [11000]
      ..names = {'S1': '小陈'}
      ..segments = [
        Segment(
          id: 'e1',
          start: 8000,
          end: 9500,
          speaker: 'S1',
          raw: '错误版本',
          text: '逐字稿原文',
        ),
      ]
      ..minutes = {
        'summary': '公布 *进度*',
        'decisions': [
          {
            'text': '维持排期',
            'evidenceSegmentIds': ['e1'],
          },
        ],
        'actions': [
          {
            'text': '完成复核',
            'ownerId': 'S1',
            'ownerName': '过期姓名',
            'dueText': '周四',
          },
        ],
        'uncertainties': [
          {'text': '日期未定'},
        ],
        'proposals': [
          {'text': '讨论方案'},
        ],
        'speakerSummaries': [
          {'text': '发言摘要内容', 'ownerName': '外部顾问'},
        ],
      };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('各项正文可独立导出，原会议和发言均保持不变', () async {
    final m = _meeting();
    final original = jsonEncode(m);
    const content = {
      ExportSection.notes: '仅个人可见的笔记',
      ExportSection.summary: '公布 *进度*',
      ExportSection.decisions: '维持排期',
      ExportSection.actions: '完成复核',
      ExportSection.proposals: '讨论方案',
      ExportSection.uncertainties: '日期未定',
      ExportSection.speakerSummaries: '发言摘要内容',
      ExportSection.transcript: '逐字稿原文',
    };
    expect(
      Exports.available(m),
      unorderedEquals(
        ExportSection.values.where((s) => s != ExportSection.markdown),
      ),
    );
    for (final section in content.keys) {
      final doc = Exports.preview(m, 'TXT', sections: {section});
      final text = utf8.decode(await doc.bytes());
      expect(text, doc.entries.map((entry) => entry.$2).join());
      expect(doc.filename, '会议记录.txt');
      expect(text, contains(content[section]));
      for (final other in content.keys.where((part) => part != section)) {
        expect(text, isNot(contains(content[other])));
      }
      for (final secret in [
        '内部报告',
        '2026',
        '小陈',
        '过期姓名',
        '外部顾问',
        '仅供组内',
        '原音',
        '00:00:',
        '错误版本',
        'never-share',
        'private-id',
      ]) {
        expect(text, isNot(contains(secret)));
      }
    }
    expect(jsonEncode(m), original);
    expect(
      () => Exports.preview(m, 'PDF', sections: {}),
      throwsFormatException,
    );
  });

  test('预览只包含勾选的内容，导出快照不会读取预览后修改的会议', () async {
    final m = _meeting();
    final selected = {ExportSection.summary, ExportSection.decisions};
    final docs = [
      for (final format in ['PDF', 'DOCX', 'MD', 'TXT'])
        Exports.preview(m, format, sections: selected),
    ];
    m.minutes['summary'] = '修改后的私密内容';
    selected.addAll(ExportSection.values);

    for (final doc in docs) {
      final preview = doc.entries.map((entry) => entry.$2).join();
      expect(preview, contains('维持排期'));
      expect(preview, contains('公布'));
      expect(preview, isNot(contains('私密')));
      expect(preview, isNot(contains('原音')));
      expect(preview, isNot(contains('逐字稿')));
      expect(doc.filename, startsWith('会议记录.'));
      final data = await doc.bytes();
      switch (doc.type) {
        case 'PDF':
          expect(latin1.decode(data), startsWith('%PDF-'));
          expect(doc.entries, docs[1].entries);
        case 'DOCX':
          final word = ZipDecoder().decodeBytes(data);
          final xml = utf8.decode(word.findFile('word/document.xml')!.content);
          for (final entry in doc.entries) {
            expect(xml, contains(entry.$2));
          }
          for (final secret in ['内部报告', '小陈', '完成复核', '逐字稿原文', '私密']) {
            expect(xml, isNot(contains(secret)));
          }
        default:
          expect(utf8.decode(data), preview);
          if (doc.type == 'MD') expect(preview, contains(r'\*进度\*'));
      }
    }
  });

  test('引用只显示时间，可单独去除；发言人和手填负责人受同一开关控制', () async {
    final m = _meeting();
    final selected = {
      ExportSection.decisions,
      ExportSection.actions,
      ExportSection.speakerSummaries,
      ExportSection.evidence,
      ExportSection.speakers,
    };
    final text = utf8.decode(await Exports.bytes(m, 'TXT', sections: selected));
    expect(text, contains('原音    00:00:08'));
    expect(text, contains('负责人    小陈'));
    expect(text, contains('外部顾问'));
    expect(text, isNot(contains('过期姓名')));
    expect(text, isNot(contains('逐字稿原文')));
    selected.removeAll({ExportSection.speakers, ExportSection.evidence});
    final hidden = utf8.decode(
      await Exports.bytes(m, 'TXT', sections: selected),
    );
    expect(hidden, isNot(contains('00:00:08')));
    expect(hidden, isNot(contains('小陈')));
    expect(hidden, isNot(contains('外部顾问')));
    expect(hidden, contains('期限    周四'));
  });

  test('字幕必须明确勾选逐字稿，可隐藏发言人和文件名中的标题', () async {
    final m = _meeting();
    expect(
      () => Exports.preview(m, 'SRT', sections: {ExportSection.summary}),
      throwsFormatException,
    );
    final doc = Exports.preview(m, 'SRT', sections: {ExportSection.transcript});
    expect(doc.filename, '会议记录.srt');
    expect(
      utf8.decode(await doc.bytes()),
      '1\r\n00:00:08,000 --> 00:00:09,500\r\n逐字稿原文\r\n\r\n',
    );
    expect(utf8.decode(await doc.bytes()), doc.entries.single.$2);
  });

  Future<void> tap(WidgetTester tester, String label) async {
    final findLabel = find.text(label);
    await tester.ensureVisible(findLabel);
    await tester.pumpAndSettle();
    await tester.tap(findLabel);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, Meeting m) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: TextButton(
              onPressed: () => showExportPreview(ctx, m),
              child: const Text('导出'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, '导出');
  }

  testWidgets('窄屏可只选摘要，返回修改选择不丢失，切换字幕不会自动恢复逐字稿', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final m = _meeting();
    final original = jsonEncode(m);
    await open(tester, m);
    await tap(tester, '全部取消');
    await tap(tester, '预览文件');
    expect(find.text('导出预览'), findsNothing);
    await tap(tester, '会议摘要');
    await tap(tester, '预览文件');
    expect(find.text('导出预览'), findsOneWidget);
    expect(find.text('会议记录.pdf'), findsOneWidget);
    expect(find.text('公布 *进度*'), findsOneWidget);
    expect(find.text('逐字稿原文'), findsNothing);
    expect(find.text('导出并分享'), findsOneWidget);
    await tester.tap(find.byTooltip('调整导出内容'));
    await tester.pumpAndSettle();
    await tap(tester, 'SRT');
    expect(find.text('导出字幕需要勾选逐字稿。'), findsOneWidget);
    await tap(tester, '逐字稿');
    await tap(tester, '预览文件');
    expect(
      find.textContaining('00:00:08,000 --> 00:00:09,500'),
      findsOneWidget,
    );
    expect(find.textContaining('小陈'), findsNothing);
    expect(find.text('会议记录.srt'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, 'MD');
    await tap(tester, '预览文件');
    expect(find.textContaining(r'公布 \*进度\*'), findsOneWidget);
    expect(jsonEncode(m), original);
    expect(tester.takeException(), isNull);
  });

  testWidgets('仅手填的待办可预览，缺少逐字稿时禁止导出字幕', (tester) async {
    final m = _meeting()
      ..segments.clear()
      ..minutes = {
        'actions': [
          {'text': '手填事项', 'ownerName': '手填负责人'},
        ],
      };
    await open(tester, m);
    await tap(tester, 'SRT');
    expect(find.textContaining('暂无可导出的字幕'), findsOneWidget);
    await tap(tester, 'DOCX');
    await tap(tester, '预览文件');
    expect(find.text('内部报告.docx'), findsOneWidget);
    expect(find.textContaining('手填事项'), findsOneWidget);
    expect(find.textContaining('手填负责人'), findsOneWidget);
    expect(find.text('逐字稿'), findsNothing);
  });

  testWidgets('桌面导出的左右视图独立滚动，格式和正文实时更新，缩放切换到手机后保留选项', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1024, 768);
    addTearDown(t.view.reset);
    final meeting = _meeting()
      ..segments.addAll([
        for (int i = 1; i <= 120; i++)
          Segment(
            id: 'extra$i',
            speaker: 'S1',
            text: '很长的发言 $i',
            start: i * 10000,
            end: i * 10000 + 1000,
          ),
      ]);
    await open(t, meeting);
    final window = find.byKey(const ValueKey('export-window'));
    expect(t.getSize(window).width, lessThanOrEqualTo(1024 * .92));
    expect(t.getSize(window).height, lessThanOrEqualTo(768 * .9));
    expect(t.getCenter(window), const Offset(512, 384));
    expect(find.text('导出'), findsOneWidget);
    expect(find.text('预览文件'), findsNothing);
    expect(find.text('内部报告.pdf'), findsOneWidget);
    final fileOptions = find.byKey(const PageStorageKey('export-options'));
    final preview = find.byKey(const PageStorageKey('export-document'));
    expect(t.getRect(fileOptions).right, lessThan(t.getRect(preview).left));
    final before = t.getCenter(find.text('文件格式'));
    await t.drag(preview, const Offset(0, -1300));
    await t.pumpAndSettle();
    expect(t.getCenter(find.text('文件格式')), before);
    expect(find.text('内部报告.pdf'), findsNothing);
    await t.drag(preview, const Offset(0, 1500));
    await t.pumpAndSettle();
    await tap(t, '全部取消');
    expect(preview, findsNothing);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, '导出并分享'))
          .onPressed,
      isNull,
    );
    await tap(t, '会议摘要');
    await tap(t, 'MD');
    expect(find.text('会议记录.md'), findsOneWidget);
    expect(find.textContaining(r'公布 \*进度\*'), findsOneWidget);
    expect(find.textContaining('逐字稿原文'), findsNothing);
    t.view.physicalSize = const Size(390, 844);
    await t.pumpAndSettle();
    expect(window, findsNothing);
    await tap(t, '预览文件');
    expect(find.text('会议记录.md'), findsOneWidget);
    t.view.physicalSize = const Size(1920, 1080);
    await t.pumpAndSettle();
    expect(t.getSize(window).width, lessThanOrEqualTo(1200));
    expect(find.text('会议记录.md'), findsOneWidget);
    await t.tap(find.byTooltip('关闭导出与分享'));
    await t.pumpAndSettle();
    expect(window, findsNothing);
    expect(find.text('导出'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Markdown 宽屏 Word 表格与原文切换，Esc 关闭并恢复焦点，重复触发只开一个窗口', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1440, 900);
    addTearDown(t.view.reset);
    final node = FocusNode();
    addTearDown(node.dispose);
    const source = '# 交付清单\n\n|任务|负责人|\n|---|---|\n|发布|小陈|';
    final meeting = _meeting()..markdown = source;
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              focusNode: node,
              autofocus: true,
              onPressed: () {
                for (var i = 0; i < 2; i++) {
                  showExportPreview(
                    context,
                    meeting,
                    mode: MinuteMode.markdown,
                  );
                }
              },
              child: const Text('导出'),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(node.hasFocus, isTrue);
    await tap(t, '导出');
    expect(node.hasFocus, isFalse);
    expect(find.byType(ExportOptions), findsOneWidget);
    expect(find.text(source), findsOneWidget);
    await tap(t, 'DOCX');
    expect(find.text('会议记录.docx'), findsOneWidget);
    expect(find.text('发布'), findsOneWidget);
    expect(find.text('逐字稿原文'), findsNothing);
    await tap(t, '全选');
    expect(find.text('内部报告.docx'), findsOneWidget);
    await tap(t, '仅导出 Markdown 正文');
    expect(find.text('会议记录.docx'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump(const Duration(milliseconds: 10));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(ExportOptions), findsNothing);
    expect(node.hasFocus, isTrue);
    expect(t.takeException(), isNull);
  });
}
