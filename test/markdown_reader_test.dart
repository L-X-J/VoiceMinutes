import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/detail.dart';
import 'package:voiceminutes/markdown_reader.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  bool fail = false;
  Map<String, String> records = {};

  @override
  Future<void> replace(Map<String, String> records) async {
    if (fail) throw StateError('disk full');
    this.records = records;
  }
}

void main() {
  const document = '# 研发小组\n\n保留**原文**。  \n下一行\n';
  late Meeting m;
  late _Memory vault;
  late List<MethodCall> calls;

  setUp(() {
    m = Meeting(id: 'weekly', title: '产品例会', dir: 'local', ms: 60000)
      ..status = 'ready'
      ..segments = [
        Segment(id: '1', start: 1000, end: 5000, speaker: 'S1', text: '周一验收'),
      ]
      ..minutes = {'summary': '验收结果'}
      ..markdown = document;
    store.db = vault = _Memory();
    store.meetings
      ..clear()
      ..add(m);
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audio, (call) async {
          calls.add(call);
          return null;
        });
  });

  Future<void> openMeeting(WidgetTester tester, {ThemeData? theme}) async {
    await tester.pumpWidget(MaterialApp(theme: theme, home: DetailPage(m)));
    // Disposing the previous test's player may send stopPlayer when a
    // previous assertion failed. Only record effects of this interaction.
    calls.clear();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  test('only absolute web URLs without embedded credentials are allowed', () {
    for (final link in <String?>[
      null,
      '',
      '/relative',
      'file:///etc/passwd',
      'javascript:alert(1)',
      'javascript%3aalert(1)',
      'data:text/html,hello',
      'ftp://example.org',
      'https://fake@example.org',
      'http:\\example.org',
      'intent:open',
      '//example.org',
      'https://',
      'http:\n//example.org',
      'resource:/secret',
    ]) {
      expect(markdownWebLink(link), isNull, reason: link);
    }
    expect(
      markdownWebLink('https://example.org/a?q=1#demo')?.host,
      'example.org',
    );
    expect(markdownWebLink('http://example.org')?.scheme, 'http');
  });

  testWidgets(
    'links require approval and images never create image providers',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SafeMarkdown('''
[外部网站](https://example.org/)

[不安全链接](javascript:danger)

![远程](https://example.org/tracker.gif)
![本地](file:///private/data)
![嵌入](data:image/png;base64,AA==)
![资源](resource:assets/secret)

<img src="https://example.org/tracker.gif"><script>alert(1)</script>
'''),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(find.textContaining('图片未加载'), findsNWidgets(4));
      await tap(tester, find.text('不安全链接', findRichText: true).first);
      expect(find.textContaining('已阻止'), findsOneWidget);
      await tap(tester, find.text('外部网站', findRichText: true).first);
      expect(find.text('打开外部网页？'), findsOneWidget);
      expect(find.text('https://example.org/'), findsOneWidget);
      await tap(tester, find.text('取消'));
    },
  );

  testWidgets(
    'GFM notes render with selectable text and a scrolling table in dark mode',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: SafeMarkdown('''
# 标题一
## 标题二
### 标题三
#### 标题四
##### 标题五
###### 标题六

中文段落 **粗体** _强调_ ~~删除~~ `inline`
下一行

1. 第一步
   - 子项
2. 第二步

- [x] 完成
- [ ] 待定

> 引用

---

```dart
print("code");
```

| 产品 | 规格 | 时间 | 测试 | 验收方式 |
| --- | --- | --- | --- | --- |
| 声笺 | 最近更新 | 周一中午 | 版本测试 | 线上验收 |
'''),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(find.byType(Table), findsOneWidget);
      final all = tester.widgetList<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(
        all.where((view) => view.scrollDirection == Axis.horizontal),
        isNotEmpty,
      );
      expect(find.text('标题六', findRichText: true), findsOneWidget);
      expect(find.text('子项', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'desktop mode changes only the reader, without submitting ASR or mutating the meeting',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      final original = jsonEncode(m);
      await openMeeting(tester, theme: ThemeData(fontFamily: 'VM Sans'));
      for (final mode in MinuteMode.values) {
        final button = tester.widget<TextButton>(
          find.widgetWithText(TextButton, mode.label),
        );
        expect(button.style?.textStyle?.resolve({})?.fontFamily, 'VM Sans');
      }
      expect(find.text('验收结果'), findsOneWidget);
      await tap(tester, find.text('自由 Markdown'));
      expect(find.text('周一验收'), findsOneWidget);
      expect(find.byType(SafeMarkdown), findsOneWidget);
      expect(find.text('会议摘要'), findsNothing);
      await tap(tester, find.text('源码'));
      expect(find.text(document), findsOneWidget);
      expect(
        tester
            .widget<EditableText>(find.text(document))
            .style
            .fontFamilyFallback,
        contains('VM Sans'),
      );
      await tap(tester, find.text('预览'));
      await tap(tester, find.byTooltip('展开阅读'));
      expect(find.byType(SafeMarkdown), findsNWidgets(2));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SafeMarkdown), findsOneWidget);
      await tap(tester, find.text('结构化纪要'));
      expect(find.text('验收结果'), findsOneWidget);
      expect(calls, isEmpty);
      expect(vault.records, isEmpty);
      expect(jsonEncode(m), original);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'empty result offers generation from the current transcript without an automatic request',
    (tester) async {
      m.markdown = '';
      await openMeeting(tester);
      await tap(tester, find.text('自由 Markdown'));
      expect(find.text('生成自由 Markdown'), findsOneWidget);
      expect(find.textContaining('无需重新上传录音'), findsOneWidget);
      expect(calls, isEmpty);
      await tap(tester, find.text('手动编写 Markdown'));
      await tester.enterText(find.byType(TextField), ' 手写笔记  \n');
      await tester.pump();
      await tap(tester, find.text('保存'));
      expect(m.markdown, ' 手写笔记  \n');
      expect(m.minutes['summary'], '验收结果');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'editor guards drafts, retries after failed writes and restores only Markdown history',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      m.minuteMode = MinuteMode.markdown;
      final structured = jsonEncode(m.minutes);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: DetailPage(m),
          ),
        ),
      );
      await tap(tester, find.byTooltip('编辑源码'));
      await tester.enterText(find.byType(TextField), '  ');
      await tester.pumpAndSettle();
      expect(find.text('正文不能为空'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '草稿');
      await tap(tester, find.byTooltip('取消编辑'));
      await tap(tester, find.text('放弃修改'));
      expect(m.markdown, document);
      expect(m.markdownRevisions, isEmpty);
      await tap(tester, find.byTooltip('编辑源码'));
      const revised = '# 验收\n\n- 新版本  \n';
      await tester.enterText(find.byType(TextField), revised);
      await tap(tester, find.byTooltip('预览草稿'));
      expect(find.text('验收', findRichText: true), findsOneWidget);
      await tap(tester, find.byTooltip('返回源码'));
      vault.fail = true;
      await tap(tester, find.text('保存'));
      expect(find.textContaining('未能保存'), findsOneWidget);
      expect(m.markdownRevisions, isEmpty);
      expect(m.markdown, document);
      vault.fail = false;
      await tap(tester, find.text('保存'));
      expect(m.markdown, revised);
      expect(m.markdownRevisions.single['markdown'], document);
      await tap(tester, find.byTooltip('Markdown 操作'));
      await tap(tester, find.text('历史版本'));
      await tap(tester, find.text(document.trim()));
      await tap(tester, find.text('恢复'));
      await tap(tester, find.text('确认恢复'));
      expect(m.markdown, document);
      expect(m.markdownRevisions.first['markdown'], revised);
      expect(m.revisions, isEmpty);
      expect(jsonEncode(m.minutes), structured);
      expect(m.segments.single.text, '周一验收');
      expect(jsonDecode(vault.records[m.id]!)['markdown'], document);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (label, plain) in [('复制 Markdown 原文', false), ('复制纯文本', true)]) {
    testWidgets('clipboard preserves the selected format using $label', (
      tester,
    ) async {
      m.minuteMode = MinuteMode.markdown;
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add(call.arguments['text']);
          }
          return null;
        },
      );
      await openMeeting(tester);
      // The toolbar is already visible. ensureVisible would also scroll the
      // surrounding horizontal TabBarView and dispose the menu's owning tab.
      await tester.tap(find.byTooltip('Markdown 操作'));
      await tester.pumpAndSettle();
      expect(find.byType(SafeMarkdown), findsOneWidget);
      final item = find.widgetWithText(PopupMenuItem<String>, label);
      expect(item.hitTestable(), findsOneWidget);
      await tester.tap(item);
      await tester.pumpAndSettle();
      expect(item, findsNothing);
      expect(find.text('已$label'), findsOneWidget);
      if (plain) {
        expect(copied.single, contains('保留原文。'));
        expect(copied.single, isNot(contains('**')));
      } else {
        expect(copied.single, document);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'the confirmed job becomes visible and unrelated results do not retry failed work',
    (tester) async {
      await openMeeting(tester);
      await tap(tester, find.text('结构化纪要'));
      m
        ..status = 'processing'
        ..minuteMode = MinuteMode.markdown;
      await store.save();
      await tester.pump();
      expect(find.byType(SafeMarkdown), findsOneWidget);
      expect(find.text('暂停处理'), findsOneWidget);
      m.status = 'failed';
      await store.save();
      await tester.pumpAndSettle();
      expect(find.text('继续生成纪要'), findsOneWidget);
      await tap(tester, find.text('结构化纪要'));
      expect(find.text('验收结果'), findsOneWidget);
      expect(find.text('继续生成纪要'), findsNothing);
      expect(calls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'an interrupted document can resume after the other mode succeeded',
    (tester) async {
      m.checkpoint['markdownJob'] = {
        'memo': {'test': '片段'},
      };
      await openMeeting(tester);
      expect(find.text('继续生成纪要'), findsNothing);
      await tap(tester, find.text('自由 Markdown'));
      expect(find.text('继续生成纪要'), findsOneWidget);
      expect(find.byType(SafeMarkdown), findsOneWidget);
      expect(m.checkpoint['markdownJob']['memo']['test'], '片段');
      expect(calls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'speaker edits mark both outputs stale without overwriting either',
    (tester) async {
      await openMeeting(tester);
      await tap(tester, find.text('发言人'));
      await tap(tester, find.byTooltip('设置姓名'));
      await tester.enterText(find.byType(TextFormField), '小周');
      await tap(tester, find.text('保存'));
      await tap(tester, find.text('纪要'));
      expect(find.textContaining('逐字稿或发言人已修改'), findsOneWidget);
      await tap(tester, find.text('自由 Markdown'));
      expect(find.textContaining('逐字稿或发言人已修改'), findsOneWidget);
      expect(m.markdown, document);
      expect(m.minutes['summary'], '验收结果');
      expect(calls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
