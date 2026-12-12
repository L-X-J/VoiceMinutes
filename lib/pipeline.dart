import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import 'ai/bailian.dart';
import 'ai/minutes.dart';
import 'models.dart';
import 'voice.dart';

typedef ReadPcm = Future<Uint8List> Function(int start, int end);
typedef SaveCheckpoint = Future<void> Function();

/// One instance per operation. Resume with a new instance and the encrypted
/// local checkpoint. User mappings and biometric vectors never enter prompts.
class Pipeline {
  Pipeline({
    required String key,
    String workspace = '',
    http.Client? client,
    VoiceEngine? voice,
  }) : _cloud = Bailian(key, workspace, client: client),
       _voice = voice ?? VoiceEngine();

  final Bailian _cloud;
  final VoiceEngine _voice;
  bool _cancelled = false;

  Future<void> test() async {
    try {
      final asset = await rootBundle.load('assets/probe.wav');
      await _cloud.probe(Uint8List.sublistView(asset));
    } finally {
      _cloud.close();
    }
  }

  void cancel() {
    _cancelled = true;
    _cloud.close();
  }

  void _check() {
    if (_cancelled) throw const ProcessingFailure('任务已停止，已完成的步骤已保留');
  }

  Future<void> run(
    Meeting m, {
    required ReadPcm read,
    required SaveCheckpoint save,
    required Map<String, List<List<double>>> profiles,
  }) async {
    Future<void> stage(String label, double progress) async {
      _check();
      m.stage = label;
      m.progress = progress;
      await save();
    }

    try {
      _check();
      // A complete saved transcript may be re-summarized without re-uploading.
      if (m.checkpoint['asrDone'] != true &&
          (m.segments.isEmpty || m.checkpoint.containsKey('cursor'))) {
        await _transcribe(m, read, stage, profiles);
      }
      _check();
      final memo = (m.checkpoint['agents'] ??= <String, dynamic>{}) as Json;
      final source = m.segments
          .where((s) => s.raw.isNotEmpty || s.text.isNotEmpty)
          .toList();
      final output = await MinuteProcessor(
        _cloud,
        memo,
        stage,
      ).generate(source);
      _check();
      m.minutes = output;
      m.checkpoint.clear();
      await stage('纪要已生成', 1);
    } on ProcessingFailure {
      rethrow;
    } catch (_) {
      _check();
      throw const ProcessingFailure('处理未完成，请检查录音文件和本机存储后继续');
    } finally {
      await _voice.dispose();
      _cloud.close();
    }
  }

  Future<void> _transcribe(
    Meeting m,
    ReadPcm read,
    SaveStage stage,
    Map<String, List<List<double>>> profiles,
  ) async {
    if (m.ms <= 0) throw const ProcessingFailure('录音为空，请重新选择文件');
    final cp = m.checkpoint;
    final centers = <String, List<double>>{
      for (final entry in (cp['centers'] as Map? ?? {}).entries)
        entry.key as String: (entry.value as List)
            .cast<num>()
            .map((n) => n.toDouble())
            .toList(),
    };
    var cursor = (cp['cursor'] as int?) ?? 0;
    while (cursor < m.ms) {
      _check();
      cp['cursor'] = cursor;
      final limit = min(cursor + 60000, m.ms);
      await stage('区分发言人 · ${cursor ~/ 60000 + 1} 分钟', .70 * cursor / m.ms);
      final pcm = await read(cursor, limit);
      if (pcm.length < 32 || pcm.length.isOdd) {
        throw const ProcessingFailure('无法读取录音片段，请检查原始文件');
      }
      if (cp['windowEnd'] == null) {
        _check();
        final size = min(pcm.length ~/ 32, limit - cursor);
        final end = (limit == m.ms) ? size : _quietBoundary(pcm, size);
        final chunk = Uint8List.sublistView(pcm, 0, end * 32);
        final spans = await _voice.analyze(chunk, centers);
        _check();
        cp['centers'] = centers;
        cp['pending'] = _plan(spans, cursor, end);
        cp['windowEnd'] = cursor + end;
        await stage('匹配发言人', .70 * cursor / m.ms);
      }
      final pending = (cp['pending'] as List).map((e) => e as Json).toList();
      final end = cp['windowEnd'] as int;
      if (end <= cursor || end > limit || (end - cursor) * 32 > pcm.length) {
        throw const ProcessingFailure('录音长度发生变化，请重新导入');
      }
      while (pending.isNotEmpty) {
        _check();
        final row = pending.first;
        final from = row['start'] as int, to = row['end'] as int;
        final raw = Uint8List.sublistView(
          pcm,
          (from - cursor) * 32,
          (to - cursor) * 32,
        );
        // Give brief interjections one second of input by padding with
        // silence, never speech from an adjacent speaker.
        final input = raw.length < 32000
            ? (Uint8List(32000)..setRange(0, raw.length, raw))
            : raw;
        final text = await _cloud.transcribe(wav16k(input));
        if (text.isNotEmpty) {
          m.segments.add(
            Segment(
              id: 't$from',
              speaker: row['speaker'] as String,
              start: from,
              end: to,
              overlap: row['overlap'] as bool,
              raw: text,
              text: text,
            ),
          );
        }
        pending.removeAt(0);
        cp['pending'] = pending;
        await stage('语音转写 · ${(100 * to / m.ms).floor()}%', .70 * to / m.ms);
      }
      cursor = end;
      cp['cursor'] = cursor;
      cp.remove('windowEnd');
      cp.remove('pending');
      await stage(
        '语音转写 · ${(100 * cursor / m.ms).floor()}%',
        .70 * cursor / m.ms,
      );
    }
    for (final s in centers.entries) {
      if (s.value.isEmpty) continue;
      m.vectors[s.key] = s.value;
      final name = VoiceEngine.match(s.value, profiles);
      if (name != null) m.names.putIfAbsent(s.key, () => name);
    }
    cp
      ..remove('centers')
      ..remove('cursor')
      ..['asrDone'] = true;
    if (m.segments.isEmpty) throw const ProcessingFailure('没有检测到清晰人声，请试听原始录音');
    await stage('转写已完成', .71);
  }
}

/// The last five seconds offer several possible split points. Find the
/// quietest 160 ms neighborhood so a long utterance is less likely to break
/// in the middle of a word.
int _quietBoundary(Uint8List pcm, int size) {
  if (size < 55000) return size;
  final view = ByteData.sublistView(pcm);
  var score = double.infinity;
  var at = size;
  for (var end = size - 80; end >= size - 5000; end -= 40) {
    var power = 0.0;
    for (var offset = (end - 80) * 32; offset < (end + 80) * 32; offset += 8) {
      final sample = view.getInt16(offset, Endian.little);
      power += sample * sample;
    }
    if (power < score) {
      score = power;
      at = end;
    }
  }
  return at;
}

List<Json> _plan(List<VoiceSpan> spans, int origin, int size) {
  final out = <Json>[];
  var last = 0;
  for (final span in spans) {
    final start = span.start.clamp(last, size);
    final end = span.end.clamp(start, size);
    if (end <= start) continue;
    if (out.isNotEmpty &&
        out.last['speaker'] == span.speaker &&
        out.last['overlap'] == span.overlap &&
        start - last <= 650 &&
        origin + end - (out.last['start'] as int) <= 45000) {
      out.last['end'] = origin + end;
    } else {
      out.add({
        'start': origin + start,
        'end': origin + end,
        'speaker': span.speaker,
        'overlap': span.overlap,
      });
    }
    last = end;
  }
  return out;
}
