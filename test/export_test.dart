import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/exports.dart';
import 'package:voiceminutes/models.dart';

Meeting _fixture() =>
    Meeting(
        id: 'example',
        title: '产品评审 & 计划 <第二轮>',
        dir: '/private/local-secret',
        ms: 3651000,
        created: DateTime(2026, 6, 5, 9, 30),
      )
      ..marks = [3723]
      ..tags = ['项目组', '周会']
      ..names = {'S1': '小周', 'S2': '小李'}
      ..checkpoint = {'private': 'secret-token'}
      ..segments = [
        Segment(id: '0', start: 0, end: 0, speaker: 'S1'),
        Segment(
          id: '1',
          start: 3723,
          end: 9827,
          speaker: 'S1',
          raw: '过度十五万',
          text: '本期额度为五万，优先做小范围试点。',
        ),
        Segment(
          id: '2',
          start: 3612000,
          end: 3613980,
          speaker: 'S2',
          raw: '周三我来整理\n\n试点名单。',
        ),
      ]
      ..minutes = {
        'summary': '本期批准五万元试点额度。试点名单将在周三前整理完成。',
        'decisions': [
          {
            'text': '试点额度确定为五万元。',
            'evidenceSegmentIds': ['1', '1', 'unknown'],
          },
        ],
        'actions': [
          {
            'text': '整理试点名单',
            'ownerId': 'S2',
            'dueText': '周三',
            'evidenceSegmentIds': ['2'],
          },
        ],
        'speakerSummaries': [
          {
            'text': '提出优先试点。',
            'ownerId': 'S1',
            'evidenceSegmentIds': ['1'],
          },
        ],
      };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('字幕保留毫秒与小时，跳过空段，消除空行插入', () async {
    final text = utf8.decode(await Exports.bytes(_fixture(), 'SRT'));
    expect(
      text,
      '1\r\n00:00:03,723 --> 00:00:09,827\r\n小周：本期额度为五万，优先做小范围试点。\r\n\r\n'
      '2\r\n01:00:12,000 --> 01:00:13,980\r\n小李：周三我来整理 试点名单。\r\n\r\n',
    );
    await expectLater(
      Exports.bytes(_fixture()..segments.clear(), 'SRT'),
      throwsFormatException,
    );
    await expectLater(Exports.bytes(_fixture(), 'foo'), throwsFormatException);
  });

  test('文本使用更正稿、最新姓名与有效证据，不包含内部状态', () async {
    final m = _fixture()..names['S2'] = '李明';
    for (final ext in ['TXT', 'MD']) {
      final text = utf8.decode(await Exports.bytes(m, ext));
      expect(text, contains('负责人    李明'));
      expect(text, contains('原音    00:00:03'));
      expect(text, isNot(contains('原音    00:00:03    00:00:03')));
      expect(text, isNot(contains('secret')));
      expect(text, isNot(contains('十五万')));
      if (ext == 'MD') expect(text, contains(r'\<第二轮\>'));
    }
  });

  test('DOCX 包含文档、页脚及安全转义的中文', () async {
    final data = await Exports.bytes(_fixture(), 'docx');
    final zip = ZipDecoder().decodeBytes(data, verify: true);
    for (final name in [
      '[Content_Types].xml',
      '_rels/.rels',
      'word/footer1.xml',
      'word/_rels/document.xml.rels',
    ]) {
      expect(zip.findFile(name), isNotNull);
    }
    final xml = utf8.decode(zip.findFile('word/document.xml')!.content);
    expect(xml, contains('产品评审 &amp; 计划 &lt;第二轮&gt;'));
    expect(xml, contains('负责人    小李'));
    expect(xml, isNot(contains('secret')));
  });

  test('PDF 内嵌中文字体并支持多页长会', () async {
    final m = _fixture();
    m.minutes['summary'] = '项目资料需要及时同步到所有与会人员。' * 170;
    final data = await Exports.bytes(m, 'PDF');
    final raw = latin1.decode(data);
    expect(raw, startsWith('%PDF-'));
    expect(raw, contains('/FontFile2'));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(raw).length, greaterThan(1));
    expect(raw, contains('%%EOF'));
  });
}
