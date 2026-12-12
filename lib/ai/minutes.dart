import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../models.dart';
import 'bailian.dart';
import 'minute_schema.dart';
import 'workflow.dart';

typedef Json = Map<String, dynamic>;
typedef SaveStage = Future<void> Function(String stage, double progress);

const _proof = '''
校对会议中文转写。只改把握极高的同音字和标点，保留原意、编号、说话人、姓名、金额、日期、否定词。
只返回需要修改的短句，最多 12 条，超过 80 字的句子跳过。逐字复制原句 id。
格式 {"edits":[{"id":"源句编号","text":"整句修正文本"}]}。没有则返回 {"edits":[]}。''';
const _rules = '''
只能依据 transcript 原始记录，edits 仅供参考。说话人匿名编号不是人名。用简体中文，保留转写中的专有名词。
每条的 evidenceSegmentIds 为 1 至 4 个 transcript 中的 id 字符串，原样复制，不能用序号、发言人或时间戳代替。
各项 text 尽量在 50 字以内，合并同类项。字段名照抄示例，所有数组都必须返回，空项填 []。''';
const _decisions = '''
提取会议决议。已明确通过的才是决议，将未确定的提案分开。被撤销的决定不能当成当前结论。
共提取最多 14 条。格式 {"decisions":[{"text":"决议","evidenceSegmentIds":["编号"]}],"proposals":[{"text":"提案","evidenceSegmentIds":["编号"]}]}。
$_rules''';
const _actions = '''
提取已确认的待办事项。不得猜测负责人和期限。只有说话人明确说「我负责」等自我认领时，ownerId 才能使用其说话人编号。
如明确提及其他人负责，保留人名在 text 中。dueText 为原文期限，负责人编号或期限不明填空字符串。
最多 14 条。格式 {"actions":[{"text":"任务","ownerId":"","dueText":"","evidenceSegmentIds":["编号"]}]}。
$_rules''';
const _verify = '''
你是会议记录核查员。以原始转写逐项复核候选，再写出会议纪要。合并重复事项，按时序处理后来的撤销和改期。
金额、期限、否定、反问及多人重叠尤其谨慎。存疑内容单列，不能写为决议。不得编造缺失内容。
简要总结讨论的主要议题。按发言人独立总结，ownerId 使用说话人编号，引用该人的发言。
任务只有发言人明确自我认领时才填写 ownerId，否则填空字符串，明确指定的其他人写在 text 中。
所有期限沿用原文，缺失或不明确时 dueText 填空字符串。概述不超过 220 字，所有列表合计最多 32 条。
按以下完整结构返回：
{"summary":"概述","speakerSummaries":[{"ownerId":"说话人编号","text":"摘要","evidenceSegmentIds":["编号"]}],
"decisions":[{"text":"决议","evidenceSegmentIds":["编号"]}],"proposals":[{"text":"提议","evidenceSegmentIds":["编号"]}],
"actions":[{"text":"任务","ownerId":"","dueText":"","evidenceSegmentIds":["编号"]}],
"uncertainties":[{"text":"存疑事项","evidenceSegmentIds":["编号"]}]}
$_rules''';

const _categories = [
  'speakerSummaries',
  'decisions',
  'proposals',
  'actions',
  'uncertainties',
];

/// Validate model output before storing or rendering any of it. The same
/// source ID index drives both the checks and the in-app seek targets.
class _Evidence {
  _Evidence(List<Segment> sources) : rows = {for (final s in sources) s.id: s};

  final Map<String, Segment> rows;

  static final _protected = RegExp(
    r'[0-9０-９]+(?:[.,:：][0-9０-９]+)*|[零〇一二三四五六七八九十百千万亿两点]+|不|没|无|未|否|别|拒绝|取消|撤销|暂停|延后|终止|%|％',
  );
  static final _commitment = RegExp(
    r'(?:我来|我负责|我会|我去|我跟进|我提交|我准备|交给我|由我|我承担|我这边会)',
  );

  static final _amounts = RegExp(
    r'[0-9０-９]+(?:[.:：][0-9０-９]+)*(?:万|亿|%|％)?|[一二三四五六七八九十百千万亿两零〇]+(?=[元万亿个天月周日号])|[一二三四五六七八九十百千万亿两零〇]+[万亿]',
  );
  static final _denied = RegExp(
    r'(?:不是|并非|取消|撤销|否决|改掉|不需要|无需|未通过|不同意|还没确定|暂不)[^。！？,，；;\n]{0,24}',
  );

  static bool _uncorroborated(String text, String original) {
    // A citation alone does not validate a claim. Require a local lexical
    // anchor, and never treat the rejected amount in "不是十五万，是五万"
    // as corroboration, or "15" as proof of "5".
    final affirmative = original.replaceAll(_denied, ' ');
    final numbers = _amounts.allMatches(affirmative).map((m) => m[0]).toSet();
    if (_amounts.allMatches(text).any((m) => !numbers.contains(m[0]))) {
      return true;
    }
    final candidate = text.toLowerCase().replaceAll(
      RegExp(r'[^一-鿿a-z0-9]'),
      '',
    );
    final reference = affirmative.toLowerCase();
    if (candidate.length < 2) return true;
    for (var i = 1; i < candidate.length; i++) {
      if (reference.contains(candidate.substring(i - 1, i + 1))) return false;
    }
    return true;
  }

  static String _protectedText(String s) =>
      _protected.allMatches(s).map((m) => m[0]).join('|');

  static Json _decode(String response) {
    var body = response.trim();
    // Some JSON-object models wrap a valid object in a single code fence.
    // Refuse surrounding prose, partial JSON and attempts to splice objects.
    if (body.startsWith('```') && body.endsWith('```') && body.length >= 6) {
      body = body.substring(3, body.length - 3).trim();
      if (body.startsWith('json')) body = body.substring(4).trimLeft();
    }
    final obj = jsonDecode(body);
    if (obj is! Json) throw const FormatException();
    return obj;
  }

  // JSON-object mode occasionally uses snake_case or numeric IDs. Only
  // accept exact source IDs, never reinterpret a timestamp or list position.
  static String _id(Object? value) => switch (value) {
    String s => s.trim(),
    int n => n.toString(),
    _ => throw const FormatException(),
  };

  Json edits(String response) {
    final obj = _decode(response);
    final edits = <Json>[];
    if (obj['edits'] is! List) throw const FormatException();
    for (final e in obj['edits'] as List) {
      if (e is! Json || e['text'] is! String) {
        throw const FormatException();
      }
      final s = rows[_id(e['id'] ?? e['segmentId'] ?? e['segment_id'])];
      if (s == null) continue;
      final text = (e['text'] as String).trim();
      final original = s.text.isEmpty ? s.raw : s.text;
      if (text.isEmpty ||
          text == original ||
          (text.length - original.length).abs() >
              max(2, original.length ~/ 12) ||
          _protectedText(original) != _protectedText(text)) {
        continue;
      }
      // Reject broad rewrites of a short utterance, including name changes.
      final chars = original.runes.toSet();
      if (text.runes.where((c) => !chars.contains(c)).length >
          max(1, original.length ~/ 10)) {
        continue;
      }
      edits.add({'id': s.id, 'text': text});
    }
    return {'edits': edits};
  }

  Json extract(String response, List<String> keys) =>
      _extract(_decode(response), keys);

  Json _extract(Json obj, List<String> keys) {
    final result = <String, dynamic>{};
    final warnings = <Json>[];
    for (final key in keys) {
      final entries =
          obj[key] ??
          (key == 'speakerSummaries' ? obj['speaker_summaries'] : null);
      if (entries is! List) throw const FormatException();
      final items = <Json>[];
      for (final e in entries) {
        if (e is! Json || e['text'] is! String) {
          throw const FormatException();
        }
        final refs = e['evidenceSegmentIds'] ?? e['evidence_segment_ids'];
        if (refs is! List) throw const FormatException();
        final text = (e['text'] as String).trim();
        if (text.isEmpty) continue;
        final ids = refs.map(_id).toSet();
        if (ids.isEmpty || ids.length > 6 || !ids.every(rows.containsKey)) {
          continue;
        }
        final evidence = ids.map((id) => rows[id]!).toList();
        final original = evidence
            .map((s) => s.text.isEmpty ? s.raw : s.text)
            .join('\n');
        final item = <String, dynamic>{
          'text': text,
          'evidenceSegmentIds': ids.toList(),
        };
        final owner = e['ownerId'] ?? e['owner_id'];
        if (key == 'speakerSummaries') {
          if (owner is! String ||
              owner == 'unknown' ||
              !evidence.any((s) => s.speaker == owner)) {
            continue;
          }
          item['ownerId'] = owner;
        }
        if (key == 'actions') {
          if (owner is String &&
              owner != 'unknown' &&
              evidence.any(
                (s) =>
                    s.speaker == owner &&
                    !s.overlap &&
                    _commitment.hasMatch(s.text.isEmpty ? s.raw : s.text),
              )) {
            item['ownerId'] = owner;
          }
          final due = e['dueText'] ?? e['due_text'];
          if (due is String &&
              due.trim().isNotEmpty &&
              original.contains(due)) {
            item['dueText'] = due;
          }
          item['done'] = false;
        }
        if (key == 'actions' || key == 'decisions') {
          if (_uncorroborated(text, original) ||
              evidence.every((s) => s.overlap) ||
              RegExp(r'取消|撤销|还没定|没有决定|待确认|未确定|再议|还没决定|未通过|还没有定')
                  .hasMatch(original)) {
            warnings.add({
              'text': '请核对：$text',
              'evidenceSegmentIds': ids.toList(),
            });
            continue;
          }
        }
        items.add(item);
      }
      result[key] = items;
    }
    if (warnings.isNotEmpty) {
      result['uncertainties'] = [
        ...?result['uncertainties'] as List?,
        ...warnings,
      ];
    }
    return result;
  }

  Json minutes(String response) {
    final obj = _decode(response);
    final result = _extract(obj, _categories);
    final summary = obj['summary'];
    if (summary is! String || summary.trim().isEmpty) {
      throw const FormatException();
    }
    result['summary'] = summary.trim();
    return result;
  }
}

/// ADK composes agents, but only the application controls network retries and
/// durable state. A prompt+model+input digest invalidates stale edits safely.
class MinuteProcessor {
  MinuteProcessor(this.cloud, this.memo, this.onStage);
  final Bailian cloud;
  final Json memo;
  final SaveStage onStage;
  Future<void> _writing = Future.value();

  Future<Json> _request(
    MinuteSchema output,
    String system,
    Json input,
    Json Function(String) decode,
    String stage,
    double progress,
  ) async {
    final schema = output.schema;
    final digest = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              cloud.textEndpoint.identity,
              output.schemaName,
              schema,
              system,
              input,
            ]),
          ),
        )
        .toString();
    final cached = memo[digest];
    if (cached is Json) {
      _writing = _writing.then((_) => onStage(stage, progress));
      await _writing;
      return cached;
    }
    for (var attempt = 0; attempt < 2; attempt++) {
      Json validated;
      try {
        final task = attempt == 0
            ? system
            : '$system\n请用更短的句子重写。只输出一个完整 JSON 对象，字段必须为'
                  '${(schema['required'] as List).join('、')}。保留全部数组，无内容填 []。'
                  '最多返回 10 条，每条最多 35 字，只引用最直接的证据。不要解释和 Markdown。';
        final response = await cloud.json(
          task,
          input,
          schema: schema,
          name: output.schemaName,
        );
        validated = decode(response);
      } on OutputTruncated {
        if (attempt == 0) continue;
        rethrow;
      } on FormatException {
        if (attempt == 0) continue;
        throw ProcessingFailure('${output.label}返回的格式不完整，已保留完成的步骤');
      }
      memo[digest] = validated;
      // Two parallel agents may finish in either order. Avoid an older
      // snapshot arriving at storage after the newer snapshot.
      _writing = _writing.then((_) => onStage(stage, progress));
      await _writing;
      return validated;
    }
    throw const ProcessingFailure('纪要生成失败');
  }

  Json _line(Segment s) => {
    'id': s.id,
    'speaker': s.speaker,
    'startMs': s.start,
    if (s.overlap) 'overlap': true,
    'text': s.text.isEmpty ? s.raw : s.text,
  };

  static const _maxChars = 3600;
  static const _maxRows = 72;

  // A decoder can occasionally return the whole recording as one sentence.
  // Keep its original timestamps, split only the text sent to the model and
  // never apply a fragment-sized correction to the user's complete sentence.
  Iterable<Segment> _bounded(
    List<Segment> source,
    Map<String, String> originals,
  ) sync* {
    final used = source.map((s) => s.id).toSet();
    for (final s in source) {
      final text = s.text.isEmpty ? s.raw : s.text;
      if (text.length <= _maxChars) {
        yield s;
        continue;
      }
      var from = 0;
      var n = 0;
      while (from < text.length) {
        var end = min(from + _maxChars, text.length);
        if (end < text.length) {
          final stop = text
              .substring(from, end)
              .lastIndexOf(RegExp(r'[。！？；!?;\n]'));
          if (stop >= _maxChars ~/ 2) end = from + stop + 1;
          if (text.codeUnitAt(end - 1) & 0xfc00 == 0xd800) end--;
        }
        String id;
        do {
          id = '${s.id}_part${++n}';
        } while (!used.add(id));
        originals[id] = s.id;
        yield Segment(
          id: id,
          speaker: s.speaker,
          start: s.start,
          end: s.end,
          raw: text.substring(from, end),
          overlap: s.overlap,
        );
        from = end;
      }
    }
  }

  Iterable<List<Segment>> _chunks(List<Segment> source) sync* {
    var length = 0;
    var chunk = <Segment>[];
    for (final s in source) {
      final n = (s.text.isEmpty ? s.raw : s.text).length;
      if (chunk.isNotEmpty &&
          (length + n > _maxChars || chunk.length >= _maxRows)) {
        yield chunk;
        chunk = [];
        length = 0;
      }
      chunk.add(s);
      length += n;
    }
    if (chunk.isNotEmpty) yield chunk;
  }

  Future<Json> generate(List<Segment> source) async {
    if (source.isEmpty) throw const ProcessingFailure('没有可用于生成纪要的发言');
    final originals = <String, String>{};
    final bounded = _bounded(source, originals).toList();
    final chunks = _chunks(bounded).toList();
    var results = <Json>[];
    final sourceIndex = {for (final s in source) s.id: s};
    final corrections = <Json>[];
    for (var i = 0; i < chunks.length; i++) {
      final chunk = chunks[i];
      final evidence = _Evidence(chunk);
      final data = <String, dynamic>{'transcript': chunk.map(_line).toList()};
      final suffix = chunks.length == 1 ? '' : ' · ${i + 1}/${chunks.length}';
      double progress(double step) =>
          0.72 + (0.24 * (i + step) / chunks.length);
      await onStage('校对逐字稿$suffix', progress(0));
      late Json decisions;
      late Json actions;
      await runWorkflow(
        proofread: () async {
          final obj = await _request(
            MinuteSchema.proofread,
            _proof,
            data,
            evidence.edits,
            '提取决议和待办$suffix',
            progress(0.25),
          );
          data.addAll(obj);
          corrections.addAll((obj['edits'] as List).cast<Json>());
        },
        decisions: () async {
          decisions = await _request(
            MinuteSchema.decisions,
            _decisions,
            data,
            (s) => evidence.extract(s, ['decisions', 'proposals']),
            '提取决议和待办$suffix',
            progress(0.55),
          );
        },
        actions: () async {
          actions = await _request(
            MinuteSchema.actions,
            _actions,
            data,
            (s) => evidence.extract(s, ['actions']),
            '提取决议和待办$suffix',
            progress(0.55),
          );
        },
        verify: () async {
          await onStage('核查原文证据$suffix', progress(0.75));
          results.add(
            await _request(
              MinuteSchema.verify,
              _verify,
              {...data, 'opinions': decisions, 'tasks': actions},
              evidence.minutes,
              '已核查原文$suffix',
              progress(1),
            ),
          );
        },
      );
    }
    var round = 0;
    while (results.length > 1) {
      round++;
      final reduced = <Json>[];
      // Merge in chronological groups, carrying the original evidence rather
      // than treating earlier compressed summaries as primary sources.
      for (var i = 0; i < results.length;) {
        if (i == results.length - 1) {
          reduced.add(results.last);
          break;
        }
        // Count both drafts and evidence. Reduce fan-in for dense meetings,
        // but always keep at least two drafts and their full cited sentences.
        var end = min(i + 4, results.length);
        late List<Segment> cited;
        late Json input;
        while (true) {
          final group = results.sublist(i, end);
          final refs = <String>{
            for (final obj in group)
              for (final k in _categories)
                for (final row in obj[k] as List)
                  ...(row['evidenceSegmentIds'] as List).cast<String>(),
          };
          cited = bounded.where((s) => refs.contains(s.id)).toList();
          input = {'drafts': group, 'transcript': cited.map(_line).toList()};
          if (end - i == 2 || jsonEncode(input).length <= 18000) break;
          end--;
        }
        final label =
            '汇总纪要 · 第 $round 轮 第 ${i + 1}–$end 份，共 ${results.length} 份';
        await onStage(label, 0.98);
        reduced.add(
          await _request(
            MinuteSchema.merge,
            '按时间顺序合并各段纪要，以后续明确撤回和改期为准。\n$_verify',
            input,
            _Evidence(cited).minutes,
            label,
            0.98,
          ),
        );
        i = end;
      }
      results = reduced;
    }
    // Apply accepted edits only at the final commit so restarting a failed
    // branch reuses exactly the submitted source and checkpoint digests.
    for (final e in corrections) {
      final s = sourceIndex[e['id']];
      if (s != null && (s.text.isEmpty || s.text == s.raw)) {
        s.text = e['text'];
      }
    }
    final result = results.single;
    if (originals.isEmpty) return result;
    // Never expose temporary IDs or mutate the cached, pre-merge evidence.
    return {
      'summary': result['summary'],
      for (final k in _categories)
        k: [
          for (final row in (result[k] as List).cast<Json>())
            {
              ...row,
              'evidenceSegmentIds': {
                for (final id
                    in (row['evidenceSegmentIds'] as List).cast<String>())
                  originals[id] ?? id,
              }.toList(),
            },
        ],
    };
  }
}
