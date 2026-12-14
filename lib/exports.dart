import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'models.dart';
import 'platforms/export_native.dart'
    if (dart.library.js_interop) 'platforms/export_web.dart'
    as platform;

enum ExportSection {
  notes('个人笔记'),
  summary('会议摘要'),
  decisions('会议决议'),
  actions('待办事项'),
  proposals('讨论提议'),
  uncertainties('待确认'),
  speakerSummaries('个人发言摘要'),
  transcript('逐字稿'),
  title('会议名称'),
  date('时间与时长'),
  tags('标签'),
  marks('重点标记'),
  speakers('发言人姓名'),
  evidence('原音时间点'),
  timestamps('逐字稿时间码');

  const ExportSection(this.label);
  final String label;

  bool get isContent =>
      this == notes ||
      this == summary ||
      _groups.contains(this) ||
      this == transcript;
}

const _groups = [
  ExportSection.decisions,
  ExportSection.actions,
  ExportSection.proposals,
  ExportSection.uncertainties,
  ExportSection.speakerSummaries,
];

enum ExportStyle { title, meta, heading, speaker, body }

typedef ExportEntry = (ExportStyle, String);

const _mime = {
  'PDF': 'application/pdf',
  'DOCX':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'TXT': 'text/plain',
  'MD': 'text/markdown',
  'SRT': 'application/x-subrip',
};

/// The preview and file writers share this immutable snapshot. It contains only
/// selected display fields, never a Meeting, source audio or provider state.
final class ExportDocument {
  ExportDocument._(this.type, String title, List<ExportEntry> content)
    : entries = List.unmodifiable(content) {
    final name = _plain(title)
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'^\.+|[. ]+$'), '');
    final slug = name.isEmpty
        ? '会议记录'
        : String.fromCharCodes(name.runes.take(48));
    filename = '$slug.${type.toLowerCase()}';
  }

  final String type;
  late final String filename;
  final List<ExportEntry> entries;
  bool get formatted => type == 'DOCX' || type == 'PDF';

  Future<Uint8List> bytes() async {
    if (type == 'DOCX') return compute(_word, entries);
    if (type == 'PDF') {
      final font = await rootBundle.load('assets/fonts/NotoSansSC-Regular.ttf');
      return compute(_pdf, (entries, font));
    }
    return utf8.encode(entries.map((entry) => entry.$2).join());
  }

  Future<void> share({
    required Rect sharePositionOrigin,
    bool share = true,
  }) async {
    await platform.deliverDocument(
      await bytes(),
      filename,
      _mime[type]!,
      sharePositionOrigin,
      share: share,
    );
  }
}

abstract final class Exports {
  static bool get canDownload => platform.canDownload;
  static bool get canShare => platform.canShare;
  static Future<void> downloadAudio(Meeting meeting) =>
      platform.downloadAudio(meeting.dir, meeting.title);

  static Set<ExportSection> available(Meeting m) {
    final sections = {
      ExportSection.date,
      if (_hasText(m.notes)) ExportSection.notes,
      if (_plain(m.title).isNotEmpty) ExportSection.title,
      if (m.tags.isNotEmpty) ExportSection.tags,
      if (m.marks.isNotEmpty) ExportSection.marks,
      if (_hasText(m.minutes['summary'])) ExportSection.summary,
    };
    final ids = <String>{};
    for (final s in m.segments) {
      ids.add(s.id);
      if (_hasText(_transcript(s))) {
        sections.addAll([ExportSection.transcript, ExportSection.timestamps]);
      }
      if (s.speaker.isNotEmpty) sections.add(ExportSection.speakers);
    }
    for (final group in _groups) {
      for (final row in _items(m, group)) {
        sections.add(group);
        if (_hasText(row['ownerId']) || _hasText(row['ownerName'])) {
          sections.add(ExportSection.speakers);
        }
        final refs = row['evidenceSegmentIds'];
        if (refs is List && refs.any(ids.contains)) {
          sections.add(ExportSection.evidence);
        }
      }
    }
    return sections;
  }

  static ExportDocument preview(
    Meeting m,
    String format, {
    Set<ExportSection>? sections,
  }) {
    final type = format.toUpperCase();
    if (!_mime.containsKey(type)) throw const FormatException('不支持的导出格式');
    final selected = sections ?? ExportSection.values.toSet();
    final title = selected.contains(ExportSection.title) ? m.title : '';
    if (type == 'SRT') {
      if (!selected.contains(ExportSection.transcript)) {
        throw const FormatException('导出字幕需要勾选逐字稿');
      }
      return ExportDocument._(
        type,
        title,
        _srt(m, selected.contains(ExportSection.speakers)),
      );
    }
    final entries = _entries(m, selected);
    if (entries.isEmpty) throw const FormatException('请至少选择一项可导出的内容');
    return ExportDocument._(type, title, switch (type) {
      'MD' || 'TXT' => [
        for (final (kind, value) in entries)
          (ExportStyle.body, _textBlock(type, kind, value)),
      ],
      _ => entries,
    });
  }

  static Future<Uint8List> bytes(
    Meeting m,
    String format, {
    Set<ExportSection>? sections,
  }) async => preview(m, format, sections: sections).bytes();
}

String _textBlock(String type, ExportStyle kind, String value) {
  if (type == 'TXT') {
    final gap = kind == ExportStyle.heading || kind == ExportStyle.speaker;
    return gap ? '\n$value\n' : '$value\n';
  }
  final escaped = value.replaceAllMapped(
    RegExp(r'[\\`*_{}\[\]()<>#+!|~-]'),
    (match) => '\\${match[0]}',
  );
  final line = switch (kind) {
    ExportStyle.title => '# $escaped',
    ExportStyle.heading => '## $escaped',
    ExportStyle.speaker => '**$escaped**',
    _ => escaped,
  };
  return '$line\n\n';
}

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

Future<Uint8List> _pdf((List<ExportEntry>, ByteData) args) async {
  final (entries, data) = args;
  final font = pw.Font.ttf(data);
  final document = pw.Document(
    title: entries.first.$1 == ExportStyle.title ? entries.first.$2 : '会议记录',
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
    ExportStyle.title: style(_ink, 22),
    ExportStyle.meta: muted,
    ExportStyle.heading: style(_forest, 14),
    ExportStyle.speaker: green,
    ExportStyle.body: style(_ink, 11),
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
          if (kind == ExportStyle.heading || kind == ExportStyle.speaker) ...[
            pw.NewPage(freeSpace: kind == ExportStyle.heading ? 92 : 58),
            pw.SizedBox(height: kind == ExportStyle.heading ? 10 : 4),
          ],
          pw.Text(value, style: styles[kind], overflow: pw.TextOverflow.span),
          pw.SizedBox(height: kind == ExportStyle.speaker ? 2 : 6),
        ],
      ],
    ),
  );
  return document.save();
}

Uint8List _word(List<ExportEntry> entries) {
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
      ExportStyle.title => (_ink, 42, 0, 140),
      ExportStyle.meta => (_muted, 19, 0, 60),
      ExportStyle.heading => (_forest, 30, 260, 90),
      ExportStyle.speaker => (_forest, 21, 120, 45),
      ExportStyle.body => (_ink, 22, 0, 100),
    };
    final display = kind != ExportStyle.meta && kind != ExportStyle.body;
    body.write('''
<w:p>
 <w:pPr>
  ${display ? '<w:keepNext/>' : ''}
  <w:spacing w:before="$before" w:after="$after" w:line="320" w:lineRule="auto"/>
  ${kind == ExportStyle.heading ? '<w:outlineLvl w:val="0"/>' : ''}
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

List<ExportEntry> _srt(Meeting m, bool speakers) {
  final cues = <ExportEntry>[];
  for (final segment in m.segments) {
    final text = _plain(_transcript(segment));
    if (segment.end <= segment.start || segment.start < 0 || text.isEmpty) {
      continue;
    }
    final cue = (speakers ? '${_speaker(m, segment)}：$text' : text)
        .replaceAll('<', '＜')
        .replaceAll('>', '＞');
    cues.add((
      ExportStyle.body,
      '${cues.length + 1}\r\n'
          '${_time(segment.start, millis: true)} --> ${_time(segment.end, millis: true)}\r\n'
          '$cue\r\n\r\n',
    ));
  }
  if (cues.isEmpty) throw const FormatException('暂无可导出的字幕，请先完成转写');
  return cues;
}

bool _hasText(Object? text) => text is String && _plain(text).isNotEmpty;

Iterable<Map> _items(Meeting m, ExportSection group) {
  final rows = m.minutes[group.name];
  if (rows is! List) return const [];
  return rows.whereType<Map>().where((item) => _hasText(item['text']));
}

String _owner(Meeting m, Map item) {
  final id = item['ownerId'];
  if (id is String && id.trim().isNotEmpty) return _plain(m.display(id));
  final name = item['ownerName'];
  return name is String ? _plain(name) : '';
}

List<ExportEntry> _entries(Meeting m, Set<ExportSection> sections) {
  final entries = <ExportEntry>[];
  void append(ExportStyle kind, String text) {
    for (final line in const LineSplitter().convert(text)) {
      final value = _plain(line);
      if (value.isNotEmpty) entries.add((kind, value));
    }
  }

  void body(String text) => append(ExportStyle.body, text);

  final showNames = sections.contains(ExportSection.speakers);
  if (sections.contains(ExportSection.title)) {
    append(
      ExportStyle.title,
      _plain(m.title).isEmpty ? '会议记录' : _plain(m.title),
    );
  }
  if (sections.contains(ExportSection.date)) {
    final date = m.created.toLocal();
    final stamp =
        '${date.year} 年 ${date.month} 月 ${date.day} 日   ${_two(date.hour)}:${_two(date.minute)}';
    append(ExportStyle.meta, '$stamp      /      ${_time(m.ms)}');
  }
  if (showNames) {
    final speakers = m.segments
        .where(
          (s) =>
              s.speaker.isNotEmpty &&
              s.speaker != 'overlap' &&
              s.speaker != 'unknown',
        )
        .map((s) => _plain(m.display(s.speaker)))
        .toSet();
    if (speakers.isNotEmpty) {
      append(ExportStyle.meta, '发言人    ${speakers.join('、')}');
    }
  }
  if (sections.contains(ExportSection.tags) && m.tags.isNotEmpty) {
    append(ExportStyle.meta, '标签    ${m.tags.join('、')}');
  }
  if (sections.contains(ExportSection.marks) && m.marks.isNotEmpty) {
    append(ExportStyle.meta, '重点标记    ${m.marks.map(_time).join('    ')}');
  }

  if (sections.contains(ExportSection.notes) && _hasText(m.notes)) {
    append(ExportStyle.heading, ExportSection.notes.label);
    body(m.notes);
  }
  final summary = m.minutes['summary'];
  if (sections.contains(ExportSection.summary) && _hasText(summary)) {
    append(ExportStyle.heading, ExportSection.summary.label);
    body(summary);
  }
  final lookup = {
    if (sections.contains(ExportSection.evidence))
      for (final segment in m.segments) segment.id: segment.start,
  };
  for (final group in _groups.where(sections.contains)) {
    var index = 0;
    for (final item in _items(m, group)) {
      final text = item['text'] as String;
      if (++index == 1) append(ExportStyle.heading, group.label);
      final name = showNames ? _owner(m, item) : '';
      final number = '${_two(index)}    ';
      if (group == ExportSection.actions) {
        final due = item['dueText'];
        final deadline = due is String && due.trim().isNotEmpty ? due : '未定';
        body('$number${item['done'] == true ? '已完成' : '待办'}    $text');
        final owner = showNames
            ? '负责人    ${name.isEmpty ? '未定' : name}      /      '
            : '';
        append(ExportStyle.meta, '$owner期限    $deadline');
      } else if (group == ExportSection.speakerSummaries && name.isNotEmpty) {
        append(ExportStyle.speaker, name);
        body(text);
      } else {
        body('$number$text');
      }
      final ids = item['evidenceSegmentIds'];
      if (lookup.isNotEmpty && ids is List) {
        final times =
            ids.map((id) => lookup[id]).whereType<int>().toSet().toList()
              ..sort();
        if (times.isNotEmpty) {
          append(ExportStyle.meta, '原音    ${times.map(_time).join('    ')}');
        }
      }
    }
  }
  if (sections.contains(ExportSection.transcript)) {
    var hasTranscript = false;
    for (final segment in m.segments) {
      final text = _transcript(segment);
      if (!_hasText(text)) continue;
      if (!hasTranscript) {
        append(ExportStyle.heading, ExportSection.transcript.label);
      }
      hasTranscript = true;
      final label = [
        if (sections.contains(ExportSection.timestamps)) _time(segment.start),
        if (showNames) _speaker(m, segment),
      ];
      if (label.isNotEmpty) append(ExportStyle.speaker, label.join('    '));
      body(text);
    }
  }
  return entries;
}
