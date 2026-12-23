import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import 'ai/bailian.dart';
import 'ai/aac.dart' if (dart.library.js_interop) 'ai/mp3_web.dart';
import 'ai/offline_transcription.dart';
import 'ai/markdown_minutes.dart';
import 'ai/catalog.dart';
import 'models.dart';
import 'usage.dart';
import 'ai/speaker_windows.dart';

typedef ReadPcm = Future<Uint8List> Function(int start, int end);
typedef SaveCheckpoint = Future<void> Function();

/// One instance per operation. Resume with a new instance and the encrypted
/// local checkpoint.
/// Markdown includes the speaker labels approved on the confirmation page.
class Pipeline {
  Pipeline({
    required String key,
    String workspace = '',
    String asrModel = Bailian.asrModel,
    String textModel = Bailian.textModel,
    TextEndpoint? textEndpoint,
    String textKey = '',
    http.Client? client,
  }) : _recognize = null,
       _service = Bailian(
         key,
         workspace,
         asrModel: asrModel,
         textModel: textModel,
         textEndpoint: textEndpoint,
         textKey: textKey,
         client: client,
       );

  Pipeline.offline({OfflineRecognizer? recognize})
    : _service = null,
      _recognize = recognize ?? recognizeLocally;

  final OfflineRecognizer? _recognize;
  final Bailian? _service;
  Bailian get _cloud => _service!;
  bool _cancelled = false;

  Future<void> test() async {
    try {
      final asset = await rootBundle.load('assets/probe.wav');
      await _cloud.probe(Uint8List.sublistView(asset));
    } finally {
      _service?.close();
    }
  }

  void cancel() {
    _cancelled = true;
    _service?.close();
  }

  void _check() {
    if (_cancelled) throw const ProcessingFailure('任务已停止，已完成的步骤已保留');
  }

  /// Pre-1.0.1 checkpoints always used the default models. A model switch can
  /// invalidate cached text work, so never silently charge a different model.
  static bool modelsChanged(Meeting m, String asrModel, TextEndpoint endpoint) {
    final cp = m.checkpoint;
    if (cp.isEmpty) return false;
    if (!m.transcriptionComplete &&
        (cp['asrModel'] ?? Bailian.legacyAsrModel) != asrModel) {
      return true;
    }
    final job = cp['markdownJob'];
    return job != null && !endpoint.matchesCheckpoint(job['textModel']);
  }

  /// Never invalidate a paid speech task ID or its cursor.
  static void resetMinutes(Meeting m) {
    m.checkpoint.remove('markdownJob');
  }

  static double? markdownEstimate(
    Meeting m,
    TextEndpoint endpoint,
    String prompt,
  ) => MarkdownProcessor.estimate(m, endpoint, prompt);

  void _snapshot(Meeting m, String prompt) {
    final cp = m.checkpoint;
    final endpoint = _cloud.textEndpoint;
    // Resume with the original instructions. Changing the endpoint starts
    // a fresh cache so we never reuse another provider's drafts.
    final previous = cp['markdownJob'];
    final resume =
        previous != null && endpoint.matchesCheckpoint(previous['textModel']);
    final saved = resume ? previous['prompt'] : prompt;
    if (saved is! String || saved.trim().isEmpty) {
      throw const ProcessingFailure('请设置 Markdown 系统提示词后重新生成');
    }
    if (resume) return;
    cp['markdownJob'] = <String, dynamic>{
      'textModel': endpoint.identity,
      'model': endpoint.model,
      'provider': endpoint.provider.name,
      'effort': endpoint.effort.name,
      'prompt': prompt,
    };
  }

  Digest _source(Meeting m) =>
      sha256.convert(utf8.encode(jsonEncode([m.segments, m.names])));

  Future<void> run(
    Meeting m, {
    required ReadPcm read,
    required SaveCheckpoint save,
    bool allowModelChange = false,
    String markdownPrompt = defaultMarkdownPrompt,
    void Function(String delta)? onMarkdownDelta,
    bool stopAfterTranscription = false,
    bool compressLongAudio = false,
    bool nativeAac = false,
    SaveCheckpoint? refresh,
    UsageSession? usage,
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
      if (_recognize != null) {
        if (m.transcriptionComplete || m.checkpoint['taskId'] != null) {
          throw const ProcessingFailure('已有逐字稿或待领取的云端任务');
        }
        await _transcribe(m, read, stage, display, false);
        return;
      }
      if (!allowModelChange &&
          modelsChanged(m, _cloud.selectedAsr, _cloud.textEndpoint)) {
        throw const ProcessingFailure('所选模型已变化，请确认新模型和费用后继续');
      }
      _cloud.usage =
          usage ??
          UsageSession(
            meetingId: m.id,
            mode: 'markdown',
            onRecord: (record) {
              UsageRecord.upsert(m.usage, record);
            },
          );
      _snapshot(m, markdownPrompt);
      // Reuse completed segments, even after an approved model switch.
      if (!m.transcriptionComplete) {
        if (m.checkpoint['asrModel'] != _cloud.selectedAsr) {
          m.checkpoint.remove('taskId');
        }
        m.checkpoint['asrModel'] = _cloud.selectedAsr;
      }
      await stage('准备处理会议', m.transcriptionComplete ? .71 : 0);
      if (!m.transcriptionComplete) {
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
      if (stopAfterTranscription) {
        await stage('转写已完成，请核对发言人', .71);
        return;
      }
      final original = _source(m);
      final cp = m.checkpoint;
      final document = await MarkdownProcessor(
        _cloud,
        cp['markdownJob'],
        stage,
        onMarkdownDelta,
      ).generate(m);
      _check();
      if (original != _source(m)) {
        throw const ProcessingFailure('逐字稿或发言人已变化，请核对后继续');
      }

      // Commit one complete document and its history atomically. If the
      // vault write fails, keep the fully validated response in the task
      // cache so saving it again does not require another paid request.
      final previousMarkdown = (
        m.markdown,
        m.markdownRevisions,
        m.markdownStale,
      );
      final previousProgress = (m.stage, m.progress);
      try {
        m.applyMarkdown(document);
        m.checkpoint = {};
        await stage('纪要已生成', 1);
      } catch (_) {
        m.checkpoint = cp;
        m.stage = previousProgress.$1;
        m.progress = previousProgress.$2;
        m.markdown = previousMarkdown.$1;
        m.markdownRevisions = previousMarkdown.$2;
        m.markdownStale = previousMarkdown.$3;
        if (original != _source(m)) m.markTranscriptChanged();
        rethrow;
      }
    } on ProcessingFailure {
      rethrow;
    } catch (_) {
      _check();
      throw const ProcessingFailure('处理未完成，请检查录音文件和本机存储后继续');
    } finally {
      _service?.close();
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
    final recognize = _recognize;
    final maxMinutes = recognize == null
        ? ModelCatalog.maxAudioMinutes(_cloud.selectedAsr)
        : null;
    if (maxMinutes != null &&
        (maxMinutes == 0 || length > maxMinutes * 60000)) {
      throw ProcessingFailure('当前模型最多支持 $maxMinutes 分钟的整段录音，未上传音频');
    }
    cp
      ..remove('pending')
      ..remove('windowEnd')
      ..remove('centers')
      ..['cursor'] = cursor;
    if (length > 0) {
      final List<Map<String, dynamic>> turns;
      if (recognize != null) {
        await stage('本机转写并区分发言人 · ${durationLabel(length)}', .1);
        // VoxWeave reads two overlapping passes, Nemotron then X-ASR.
        // Only the audio before the next window has actually been processed.
        var seenWindow = false, decoding = false;
        var lastPercent = -1;
        final result = await recognize(length, (start, end) async {
          _check();
          final bytes = await read(cursor + start, cursor + end);
          _check();
          if (bytes.length != (end - start) * 32) {
            throw const ProcessingFailure('无法读取完整录音，请检查原始文件');
          }
          if (seenWindow && start == 0) decoding = true;
          seenWindow = true;
          final percent = (decoding ? 40 : 10) + 30 * start ~/ length;
          if (percent > lastPercent) {
            lastPercent = percent;
            await display(decoding ? '正在本机转写' : '正在本机区分发言人', percent / 100);
          }
          return bytes;
        });
        _check();
        turns = localTurns(result, length);
        if (turns.isEmpty) {
          throw const ProcessingFailure('本机未识别到文字，请试听原始录音');
        }
      } else if (_cloud.selectedAsr == Bailian.fileModel) {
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
    if (recognize != null) cp['asrModel'] = Meeting.offlineAsrModel;
    await stage('转写已完成', .71);
  }
}
