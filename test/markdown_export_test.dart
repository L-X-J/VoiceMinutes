import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/export_preview.dart';
import 'package:voiceminutes/exports.dart';
import 'package:voiceminutes/models.dart';

const _mode = MinuteMode.markdown;
const _source = '''
# 小组 **进展**

## 交付

3. 首轮 *试用*
   - [x] 整理反馈
   - [ ] 补充 ~~旧~~ 新说明

> 暂定下周

| 事项 | 状态 |
| --- | --- |
| 甲 & 乙 | `a < b` |
| [入口](javascript:alert) | ![配图](https://tracker.invalid/x) |

```txt
  保留 & < >
  第二行
```
''';

Meeting _meeting() =>
    Meeting(
        id: 'synthetic-markdown',
        title: '内部项目',
        created: DateTime(2026, 9, 10, 10, 20),
        dir: 'private',
        ms: 85000,
      )
      ..markdown = _source
      ..minutes = {'summary': '结构化内容'}
      ..checkpoint = {'prompt': '仅存本机'}
      ..notes = '个人备注'
      ..names = {'S1': '小林'}
      ..segments = [
        Segment(id: 'a', start: 6000, end: 9000, speaker: 'S1', raw: '当前逐字稿'),
      ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('仅正文时 MD 逐字节保留空行、换行符、标点、HTML 和尾部空白', () async {
    const raw =
        '\r\n# 标题\r\n\r\n![图](file:///test)\n<script>1</script>  \r\n  ';
    final m = _meeting()..markdown = raw;
    final doc = Exports.preview(m, 'md', mode: _mode);
    m.markdown = '预览后的修改';
    expect(doc.filename, '会议记录.md');
    expect(doc.entries.single.$2, raw);
    expect(await doc.bytes(), utf8.encode(raw));
    final sections = Exports.available(m, mode: _mode);
    expect(sections, contains(ExportSection.markdown));
    expect(sections, isNot(contains(ExportSection.summary)));
    expect(Exports.available(m), isNot(contains(ExportSection.markdown)));
    expect(
      utf8.decode(await Exports.bytes(m, 'MD')),
      isNot(contains(m.markdown)),
    );
    expect(
      () => Exports.preview(m..markdown = ' ', 'MD', mode: _mode),
      throwsFormatException,
    );
  });

  test('Markdown 导出仅附加勾选的元数据与逐字稿，时间、时长和姓名分别可选', () async {
    final m = _meeting();
    const selected = {
      ExportSection.markdown,
      ExportSection.title,
      ExportSection.date,
      ExportSection.transcript,
      ExportSection.summary,
    };
    final doc = Exports.preview(m, 'MD', mode: _mode, sections: selected);
    final raw = utf8.decode(await doc.bytes());
    expect(raw, contains(_source));
    expect(doc.filename, '内部项目.md');
    expect(raw, contains('2026 年 9 月 10 日'));
    expect(raw, contains('当前逐字稿'));
    for (final omitted in [
      '00:01:25',
      '小林',
      '结构化内容',
      '个人备注',
      '仅存本机',
      '00:00:06',
    ]) {
      expect(raw, isNot(contains(omitted)));
    }
    final extra = utf8.decode(
      await Exports.bytes(
        m,
        'TXT',
        mode: _mode,
        sections: {
          ExportSection.markdown,
          ExportSection.duration,
          ExportSection.speakers,
          ExportSection.notes,
          ExportSection.timestamps,
          ExportSection.transcript,
        },
      ),
    );
    expect(extra, isNot(contains('2026')));
    for (final included in ['00:01:25', '小林', '个人备注', '00:00:06', '当前逐字稿']) {
      expect(extra, contains(included));
    }
  });

  test('TXT 与复制纯文本共享 GFM 解析，保留任务和表格，不使用外部资源地址', () async {
    final text = utf8.decode(
      await Exports.bytes(_meeting(), 'TXT', mode: _mode),
    );
    expect(text, markdownToPlainText(_source));
    for (final included in [
      '小组 进展',
      '3. 首轮 试用',
      '    • [x] 整理反馈',
      '[ ] 补充 旧 新说明',
      '暂定下周',
      '甲 & 乙\ta < b',
      '入口\t配图',
      '  保留 & < >\n  第二行',
    ]) {
      expect(text, contains(included));
    }
    for (final omitted in [
      '**',
      '##',
      'javascript:',
      'tracker.invalid',
      '结构化内容',
    ]) {
      expect(text, isNot(contains(omitted)));
    }
  });

  test('DOCX 使用标题层级、引用、表格和转义文本，未嵌入链接、图片和页脚', () async {
    final m = _meeting()..markdown += '\n\n###### 末尾\n\n<script>\x0b</script>';
    final doc = Exports.preview(m, 'DOCX', mode: _mode);
    final table = doc.entries.indexWhere((row) => row.$1 == ExportStyle.table);
    expect(doc.tableAt(table)[1], ['甲 & 乙', 'a < b']);
    expect(() => doc.tableAt(table).first.clear(), throwsUnsupportedError);
    m.markdown = '已经修改';
    final zip = ZipDecoder().decodeBytes(await doc.bytes(), verify: true);
    expect(zip.findFile('word/footer1.xml'), isNull);
    expect(zip.findFile('word/_rels/document.xml.rels'), isNull);
    final xml = utf8.decode(zip.findFile('word/document.xml')!.content);
    for (final included in [
      '小组 进展',
      'w:outlineLvl w:val="5"',
      '<w:pBdr>',
      '<w:ind',
      '<w:tbl>',
      '<w:tblHeader/>',
      '甲 &amp; 乙',
      'a &lt; b',
      '配图',
      '<w:br/>',
      '&lt;script&gt;',
    ]) {
      expect(xml, contains(included));
    }
    for (final omitted in [
      '<script>',
      '\x0b',
      'tracker.invalid',
      'javascript:',
      '已经修改',
      '内部项目',
    ]) {
      expect(xml, isNot(contains(omitted)));
    }
  });

  test('PDF 内嵌中文字体并跨页排版宽表、超长单元格和多行文字', () async {
    final m = _meeting()
      ..markdown +=
          '''
| 编号 | 一 | 二 | 三 | 四 | 五 | 六 | 七 | 八 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | ${'长文字' * 500} | 乙 | 丙 | 丁 | 戊 | 己 | 庚 | 最后一列 |
${'| 2 | 甲 | 乙 | 丙 | 丁 | 戊 | 己 | 庚 | 辛 |\n' * 85}

# 附录

${'长段落需要自动换行并跨页。' * 500}
''';
    final pdf = Exports.preview(m, 'PDF', mode: _mode);
    final word = Exports.preview(m, 'DOCX', mode: _mode);
    expect(pdf.entries, word.entries);
    final data = latin1.decode(await pdf.bytes());
    expect(data, startsWith('%PDF-'));
    expect(data, contains('/FontFile2'));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(data).length, greaterThan(3));
    expect(data, contains('%%EOF'));
    final zip = ZipDecoder().decodeBytes(await word.bytes());
    final xml = utf8.decode(zip.findFile('word/document.xml')!.content);
    expect(xml, contains('最后一列'));
    expect('<w:tbl>'.allMatches(xml), hasLength(3));
  });

  testWidgets('窄屏默认仅勾选 Markdown，可重置选择、复制原文、预览 Word 表格', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final m = _meeting();
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showExportPreview(context, m, mode: _mode),
              child: const Text('导出'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String text) async {
      final button = find.text(text);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await tap('导出');
    expect(find.text('会议摘要'), findsNothing);
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, 'Markdown 正文'))
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '逐字稿'))
          .selected,
      isFalse,
    );
    await tap('全选');
    await tap('仅导出 Markdown 正文');
    await tap('预览文件');
    expect(find.text('会议记录.md'), findsOneWidget);
    await tester.tap(find.byTooltip('复制导出内容'));
    await tester.pumpAndSettle();
    expect(copied, _source);
    await tester.tap(find.byTooltip('调整导出内容'));
    await tester.pumpAndSettle();
    await tap('DOCX');
    await tap('预览文件');
    expect(find.text('会议记录.docx'), findsOneWidget);
    expect(find.text('甲 & 乙'), findsOneWidget);
    expect(find.text('当前逐字稿'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
