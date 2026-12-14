import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import 'ai/bailian.dart';
import 'ai/aac.dart' if (dart.library.js_interop) 'ai/mp3_web.dart';
import 'ai/minutes.dart';
import 'ai/catalog.dart';
import 'models.dart';
import 'ai/speaker_windows.dart';

typedef ReadPcm = Future<Uint8List> Function(int start, int end);
typedef SaveCheckpoint = Future<void> Function();

/// One instance per operation. Resume with a new instance and the encrypted
/// local checkpoint. User-defined participant names never enter prompts.
class Pipeline {
  Pipeline({
    required String key,
    String workspace = '',
    String asrModel = Bailian.asrModel,
    String textModel = Bailian.textModel,
    TextEndpoint? textEndpoint,
    String textKey = '',
    http.Client? client,
  }) : _cloud = Bailian(
         key,
         workspace,
         asrModel: asrModel,
         textModel: textModel,
         textEndpoint: textEndpoint,
         textKey: textKey,
         client: client,
       );

  final Bailian _cloud;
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

  /// Pre-1.0.1 checkpoints always used the default models. A model switch can
  /// invalidate cached text work, so never silently charge a different model.
  static bool modelsChanged(Meeting m, String asrModel, String textModel) {
    final cp = m.checkpoint;
    if (cp.isEmpty) return false;
    return (!m.transcriptionComplete &&
            (cp['asrModel'] ?? Bailian.legacyAsrModel) != asrModel) ||
        (cp['textModel'] ?? Bailian.textModel) != textModel;
  }

  Future<void> run(
    Meeting m, {
    required ReadPcm read,
    required SaveCheckpoint save,
    bool allowModelChange = false,
    bool compressLongAudio = false,
    bool nativeAac = false,
    SaveCheckpoint? refresh,
  }) async {
    Future<void> update(
      String label,
      double progress,
      SaveCheckpoint write,
    ) async {
      _check();
      m.stage = label;
      m.progress = progress;
      await write();
      _check();
    }

    Future<void> stage(String label, double fraction) =>
        update(label, fraction, save);
    Future<void> display(String label, double fraction) =>
        update(label, fraction, refresh ?? save);

    try {
      _check();
      if (!allowModelChange &&
          modelsChanged(m, _cloud.selectedAsr, _cloud.textEndpoint.identity)) {
        throw const ProcessingFailure('所选模型已变化，请确认新模型和费用后继续');
      }
      m.checkpoint['textModel'] = _cloud.textEndpoint.identity;
      // Reuse completed segments, even after an approved model switch.
      if (!m.transcriptionComplete) {
        if (m.checkpoint['asrModel'] != _cloud.selectedAsr) {
          m.checkpoint.remove('taskId');
        }
        m.checkpoint['asrModel'] = _cloud.selectedAsr;
        await _transcribe(
          m,
          read,
          stage,
          display,
          compressLongAudio,
          vaultDir: nativeAac ? m.dir : null,
        );
      }
      _check();
      final memo = (m.checkpoint['agents'] ??= <String, dynamic>{}) as Json;
      final source = m.segments
          .where((s) => s.raw.isNotEmpty || s.text.isNotEmpty)
          .toList();
      // Work on a snapshot. A late correction from a cancelled request must
      // never modify a turn the user has just edited or split.
      final snapshot = [for (final s in source) Segment.fromJson(s.toJson())];
      final output = await MinuteProcessor(
        _cloud,
        memo,
        stage,
      ).generate(snapshot);
      _check();
      for (var i = 0; i < source.length; i++) {
        source[i].text = snapshot[i].text;
      }
      m.applyMinutes(output);
      m.checkpoint.clear();
      await stage('纪要已生成', 1);
    } on ProcessingFailure {
      rethrow;
    } catch (_) {
      _check();
      throw const ProcessingFailure('处理未完成，请检查录音文件和本机存储后继续');
    } finally {
      _cloud.close();
    }
  }

  // A legacy 1.0.0 meeting may already contain paid speech. Only the remaining
  // range is submitted, with a separate set of labels from that earlier job.
  static int speechOffset(Meeting m) {
    final cp = m.checkpoint;
    final cursor = ((cp['cursor'] as int?) ?? 0).clamp(0, m.ms);
    final pending = cp['pending'];
    final priorEnd = cp['windowEnd'];
    if (pending is List && priorEnd is int) {
      final first = pending.isEmpty ? priorEnd : pending.first['start'] as int;
      return first.clamp(cursor, m.ms);
    }
    return cursor;
  }

  Future<void> _transcribe(
    Meeting m,
    ReadPcm read,
    SaveStage stage,
    SaveStage display,
    bool compressLongAudio, {
    String? vaultDir,
  }) async {
    if (m.ms <= 0) throw const ProcessingFailure('录音为空，请重新选择文件');
    final cp = m.checkpoint;
    final cursor = speechOffset(m);
    final length = m.ms - cursor;
    final maxMinutes = ModelCatalog.maxAudioMinutes(_cloud.selectedAsr);
    if (maxMinutes == 0 || length > maxMinutes * 60000) {
      throw ProcessingFailure('当前模型最多支持 $maxMinutes 分钟的整段录音，未上传音频');
    }
    cp
      ..remove('pending')
      ..remove('windowEnd')
      ..remove('centers')
      ..['cursor'] = cursor;
    if (length > 0) {
      final List<Json> turns;
      if (_cloud.selectedAsr == Bailian.fileModel) {
        // Compression changes only the transport format. The model sees one
        // continuous stream, regardless of the number of local reads.
        final compress =
            (compressLongAudio || uploadCodec == 'mp3') && length >= 300000;
        final prefix = compress ? .14 : 0.0;
        final blocks = compress && cp['taskId'] == null
            ? await encodeMeeting(
                start: cursor,
                end: m.ms,
                read: read,
                vaultDir: vaultDir,
                check: _check,
                report: (label, fraction) => display(label, prefix * fraction),
              )
            : null;
        turns = await _cloud.fileTranscribe(
          aac: blocks,
          model: _cloud.selectedAsr,
          durationMs: length,
          read: (from, to) => read(from + cursor, to + cursor),
          taskId: cp['taskId'] as String?,
          onTask: (id) async {
            blocks?.clear();
            cp['taskId'] = id;
            await stage('百炼已接收 · 等待整场转写', prefix + (.70 - prefix) * .43);
          },
          report: (label, value) =>
              display(label, prefix + (.70 - prefix) * value.clamp(0, 1)),
          check: _check,
        );
      } else {
        await stage('读取本机音频 · ${durationLabel(length)}', 0);
        final pcm = Uint8List(max(length * 32, 32000));
        for (var pos = cursor; pos < m.ms; pos += 60000) {
          _check();
          final to = min(pos + 60000, m.ms);
          final bytes = await read(pos, to);
          if (bytes.length != (to - pos) * 32) {
            throw const ProcessingFailure('无法读取完整录音，请检查原始文件');
          }
          pcm.setRange((pos - cursor) * 32, (to - cursor) * 32, bytes);
          await stage(
            '读取本机音频 · ${durationLabel(to - cursor)} / ${durationLabel(length)}',
            .15 * (to - cursor) / length,
          );
        }
        await stage('云端转写并区分发言人 · ${durationLabel(length)}', .2);
        turns = await _cloud.diarize(wav16k(pcm), length);
      }
      // Map the single response once. Never infer identity across API calls.
      m.segments.addAll(
        speakerTurns(
          previous: m.segments,
          turns: turns,
          origin: cursor,
          limit: m.ms,
        ),
      );
    }
    if (m.segments.isEmpty) {
      throw const ProcessingFailure('没有检测到清晰人声，请试听原始录音');
    }
    cp
      ..remove('cursor')
      ..remove('taskId')
      ..['asrDone'] = true;
    await stage('转写已完成', .71);
  }
}
