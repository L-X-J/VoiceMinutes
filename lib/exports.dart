import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import 'models.dart';

/// Only copy display fields into the export. Never serialize the meeting's
/// processing state, recording path, speaker vectors or raw provider output.
abstract final class Exports {
  static const _mime = {
    'PDF': 'application/pdf',
    'DOCX': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'TXT': 'text/plain',
    'MD': 'text/markdown',
    'SRT': 'application/x-subrip',
  };

  static Future<void> share(Meeting m, String format) async {
    final type = format.toUpperCase();
    final data = await bytes(m, type);
    final name = _plain(m.title)
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'^\.+|[. ]+$'), '');
    final slug = name.isEmpty
        ? '会议记录'
        : String.fromCharCodes(name.runes.take(48));
    final dir = await (await getTemporaryDirectory()).createTemp('vm-export-');
    try {
      final file = File('${dir.path}/$slug.${type.toLowerCase()}');
      await file.writeAsBytes(data);
      await SharePlus.instance.share(
        ShareParams(files: [XFile(file.path, mimeType: _mime[type])]),
      );
    } finally {
      // On Android the receiving app reads share_plus's FileProvider copy.
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }

  static Future<Uint8List> bytes(Meeting m, String format) async {
    final type = format.toUpperCase();
    if (!_mime.containsKey(type)) throw FormatException('不支持的导出格式');
    if (type == 'SRT') return _srt(m);
    final entries = _entries(m);
    if (type == 'DOCX') return compute(_word, entries);
    if (type == 'PDF') {
      final font = await rootBundle.load('assets/fonts/NotoSansSC-Regular.ttf');
      return compute(_pdf, (entries, font));
    }
    final text = StringBuffer();
    for (final (kind, value) in entries) {
      if (type == 'MD') {
        final escaped = value.replaceAllMapped(
          RegExp(r'[\\`*_{}\[\]()<>#+!|~-]'),
          (match) => '\\${match[0]}',
        );
        text.writeln(switch (kind) {
          _Kind.title => '# $escaped',
          _Kind.heading => '## $escaped',
          _Kind.speaker => '**$escaped**',
          _ => escaped,
        });
        text.writeln();
      } else {
        if (kind == _Kind.heading || kind == _Kind.speaker) text.writeln();
        text.writeln(value);
      }
    }
    return utf8.encode(text.toString());
  }
}

enum _Kind { title, meta, heading, speaker, body }

typedef _Entry = (_Kind, String);

String _plain(String value) => value
    .replaceAll(RegExp(r'[\x00-\x1f\x7f\u2028\u2029\ufffe\uffff]+'), ' ')
    .trim();

String _two(int number) => number.toString().padLeft(2, '0');

String _time(int ms, {bool millis = false}) {
  final clock =
      '${_two(ms ~/ 3600000)}:${_two(ms ~/ 60000 % 60)}:${_two(ms ~/ 1000 % 60)}';
  return millis ? "$clock,${(ms % 1000).toString().padLeft(3, '0')}" : clock;
}

const _forest = '00685F';
const _ink = '172425';
const _muted = '536266';

Future<Uint8List> _pdf((List<_Entry>, ByteData) args) async {
  final (entries, data) = args;
  final font = pw.Font.ttf(data);
  final document = pw.Document(
    title: entries.first.$2,
    creator: '声笺 VoiceMinutes',
    theme: pw.ThemeData.withFont(base: font),
  );
  pw.TextStyle style(String color, double size) => pw.TextStyle(
    fontSize: size,
    lineSpacing: 3,
    color: PdfColor.fromHex(color),
  );
  final muted = style(_muted, 9);
  final green = style(_forest, 10);
  final styles = {
    _Kind.title: style(_ink, 22),
    _Kind.meta: muted,
    _Kind.heading: style(_forest, 14),
    _Kind.speaker: green,
    _Kind.body: style(_ink, 11),
  };
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(46, 36, 46, 32),
      maxPages: 2000,
      header: (context) => pw.Column(
        children: [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('声笺   /   VOICEMINUTES', style: green),
              pw.Text('会议记录', style: muted),
            ],
          ),
          pw.Divider(color: PdfColor.fromHex('D9E2E0'), height: 18),
          pw.SizedBox(height: 7),
        ],
      ),
      footer: (context) => pw.Column(
        children: [
          pw.Divider(color: PdfColor.fromHex('D9E2E0'), height: 16),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('重要事项请以会议原音为准', style: muted),
              pw.Text(
                '${context.pageNumber}  /  ${context.pagesCount}',
                style: muted,
              ),
            ],
          ),
        ],
      ),
      build: (_) => [
        for (final (kind, value) in entries) ...[
          if (kind == _Kind.heading || kind == _Kind.speaker) ...[
            pw.NewPage(freeSpace: kind == _Kind.heading ? 92 : 58),
            pw.SizedBox(height: kind == _Kind.heading ? 10 : 4),
          ],
          pw.Text(value, style: styles[kind], overflow: pw.TextOverflow.span),
          pw.SizedBox(height: kind == _Kind.speaker ? 2 : 6),
        ],
      ],
    ),
  );
  return document.save();
}

Uint8List _word(List<_Entry> entries) {
  const rel =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  const ns = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
  const preamble = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
  final zip = Archive();
  void add(String path, String xml) =>
      zip.addFile(ArchiveFile.string(path, '$preamble$xml'));
  add('[Content_Types].xml', '''
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
 <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
 <Default Extension="xml" ContentType="application/xml"/>
 <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
 <Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
</Types>''');
  String relationship(String type, String path) =>
      '''
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
 <Relationship Id="rId1" Type="$rel/$type" Target="$path"/>
</Relationships>''';
  add('_rels/.rels', relationship('officeDocument', 'word/document.xml'));
  add('word/_rels/document.xml.rels', relationship('footer', 'footer1.xml'));
  add('word/footer1.xml', '''
<w:ftr xmlns:w="$ns"><w:p>
 <w:pPr><w:jc w:val="right"/></w:pPr>
 <w:r><w:rPr><w:color w:val="$_muted"/><w:sz w:val="18"/></w:rPr><w:t xml:space="preserve">声笺  /  VoiceMinutes      </w:t></w:r>
 <w:fldSimple w:instr="PAGE"/>
</w:p></w:ftr>''');
  final body = StringBuffer();
  for (final (kind, value) in entries) {
    final (color, size, before, after) = switch (kind) {
      _Kind.title => (_ink, 42, 0, 140),
      _Kind.meta => (_muted, 19, 0, 60),
      _Kind.heading => (_forest, 30, 260, 90),
      _Kind.speaker => (_forest, 21, 120, 45),
      _Kind.body => (_ink, 22, 0, 100),
    };
    final display = kind != _Kind.meta && kind != _Kind.body;
    body.write('''
<w:p>
 <w:pPr>
  ${display ? '<w:keepNext/>' : ''}
  <w:spacing w:before="$before" w:after="$after" w:line="320" w:lineRule="auto"/>
  ${kind == _Kind.heading ? '<w:outlineLvl w:val="0"/>' : ''}
 </w:pPr>
 <w:r><w:rPr>
   <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Microsoft YaHei"/>
   ${display ? '<w:b/>' : ''}
   <w:color w:val="$color"/><w:sz w:val="$size"/><w:lang w:eastAsia="zh-CN"/>
 </w:rPr><w:t xml:space="preserve">${const HtmlEscape(HtmlEscapeMode.element).convert(value)}</w:t></w:r>
</w:p>''');
  }
  add('word/document.xml', '''
<w:document xmlns:w="$ns" xmlns:r="$rel"><w:body>
$body
 <w:sectPr>
  <w:footerReference w:type="default" r:id="rId1"/>
  <w:pgSz w:w="11906" w:h="16838"/>
  <w:pgMar w:top="1080" w:right="1080" w:bottom="1080" w:left="1080" w:header="540" w:footer="540" w:gutter="0"/>
 </w:sectPr>
</w:body></w:document>''');
  return ZipEncoder().encodeBytes(zip);
}

String _speaker(Meeting m, Segment segment) =>
    segment.overlap && segment.speaker != 'overlap'
    ? '${_plain(m.display(segment.speaker))} · 重叠'
    : _plain(m.display(segment.speaker));

String _transcript(Segment segment) =>
    segment.text.trim().isEmpty ? segment.raw : segment.text;

Uint8List _srt(Meeting m) {
  final result = StringBuffer();
  var count = 0;
  for (final segment in m.segments) {
    final text = _plain(_transcript(segment));
    if (segment.end <= segment.start || segment.start < 0 || text.isEmpty) {
      continue;
    }
    final cue = '${_speaker(m, segment)}：$text'
        .replaceAll('<', '＜')
        .replaceAll('>', '＞');
    result.write(
      '${++count}\r\n'
      '${_time(segment.start, millis: true)} --> ${_time(segment.end, millis: true)}\r\n'
      '$cue\r\n\r\n',
    );
  }
  if (count == 0) throw const FormatException('暂无可导出的字幕，请先完成转写');
  return utf8.encode(result.toString());
}

List<_Entry> _entries(Meeting m) {
  final entries = <_Entry>[];
  void append(_Kind kind, String text) {
    for (final line in const LineSplitter().convert(text)) {
      final value = _plain(line);
      if (value.isNotEmpty) entries.add((kind, value));
    }
  }

  void body(String text) => append(_Kind.body, text);

  final date = m.created.toLocal();
  final stamp =
      '${date.year} 年 ${date.month} 月 ${date.day} 日   ${_two(date.hour)}:${_two(date.minute)}';
  append(_Kind.title, _plain(m.title).isEmpty ? '会议记录' : _plain(m.title));
  append(_Kind.meta, '$stamp      /      ${_time(m.ms)}');
  final speakers = m.segments
      .where((s) => s.speaker != 'overlap' && s.speaker != 'unknown')
      .map((s) => _plain(m.display(s.speaker)))
      .toSet();
  if (speakers.isNotEmpty) append(_Kind.meta, '发言人    ${speakers.join('、')}');
  if (m.tags.isNotEmpty) append(_Kind.meta, '标签    ${m.tags.join('、')}');
  if (m.marks.isNotEmpty) {
    append(_Kind.meta, '重点标记    ${m.marks.map(_time).join('    ')}');
  }

  final summary = m.minutes['summary'];
  if (summary is String && summary.trim().isNotEmpty) {
    append(_Kind.heading, '会议摘要');
    body(summary);
  }
  final lookup = {for (final segment in m.segments) segment.id: segment.start};
  const groups = {
    'decisions': '会议决议',
    'actions': '待办事项',
    'proposals': '讨论提议',
    'uncertainties': '待确认',
    'speakerSummaries': '个人发言摘要',
  };
  for (final group in groups.entries) {
    final rows = m.minutes[group.key];
    if (rows is! List) continue;
    var index = 0;
    for (final item in rows.whereType<Map>()) {
      final text = item['text'];
      if (text is! String || text.trim().isEmpty) continue;
      if (++index == 1) append(_Kind.heading, group.value);
      final id = item['ownerId'];
      final name = id is String && id.trim().isNotEmpty
          ? _plain(m.display(id))
          : '';
      final number = '${_two(index)}    ';
      if (group.key == 'actions') {
        final due = item['dueText'];
        final deadline = due is String && due.trim().isNotEmpty ? due : '未定';
        body('$number${item['done'] == true ? '已完成' : '待办'}    $text');
        append(
          _Kind.meta,
          '负责人    ${name.isEmpty ? '未定' : name}      /      期限    $deadline',
        );
      } else if (group.key == 'speakerSummaries' && name.isNotEmpty) {
        append(_Kind.speaker, name);
        body(text);
      } else {
        body('$number$text');
      }
      final ids = item['evidenceSegmentIds'];
      if (ids is List) {
        final times =
            ids.map((id) => lookup[id]).whereType<int>().toSet().toList()
              ..sort();
        if (times.isNotEmpty) {
          append(_Kind.meta, '原音    ${times.map(_time).join('    ')}');
        }
      }
    }
  }
  var hasTranscript = false;
  for (final segment in m.segments) {
    final text = _transcript(segment);
    if (text.trim().isEmpty) continue;
    if (!hasTranscript) append(_Kind.heading, '逐字稿');
    hasTranscript = true;
    append(_Kind.speaker, '${_time(segment.start)}    ${_speaker(m, segment)}');
    body(text);
  }
  return entries;
}
