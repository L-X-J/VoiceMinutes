import 'dart:math' show max;

import 'models.dart';

/// Android can read some cloud-backed documents only after a provider streams
/// them. Never extrapolate percentages from elapsed time or encoded byte size.
class ImportProgress {
  const ImportProgress({
    this.stage = '',
    this.processedMs = 0,
    this.totalMs = 0,
    this.elapsedMs = 0,
    this.background = false,
    this.cancelling = false,
    this.saving = false,
    this.shared = false,
    this.encrypted = true,
  });

  final String stage;
  final int processedMs, totalMs, elapsedMs;
  final bool background, cancelling, saving, shared, encrypted;
  bool get started => stage.isNotEmpty;
  bool get canCancel => started && !cancelling && !saving;
  double? get fraction => saving
      ? 1
      : totalMs > 0
      ? (processedMs / totalMs).clamp(0.0, .999)
      : null;
  String get title {
    if (cancelling) return '正在取消导入';
    if (saving) return '正在写入本机会议库';
    if (!started) return shared ? '准备读取分享的录音' : '等待选择录音文件';
    return stage;
  }

  String get detail {
    if (saving) return encrypted ? '音频已加密，正在保存会议记录' : '音频未加密，正在保存会议记录';
    if (cancelling) return '正在清理临时文件，原录音不会删除';
    if (!started) return shared ? '正在获取文件访问权限' : '请从系统文件选择器中选择音频';
    final duration = totalMs > 0
        ? '已处理 ${durationLabel(processedMs.clamp(0, totalMs))} / ${durationLabel(totalMs)}'
        : processedMs > 0
        ? '已处理 ${durationLabel(processedMs)}'
        : '正在获取录音信息';
    return '$duration　用时 ${durationLabel(elapsedMs)}';
  }

  ImportProgress update(Map<String, dynamic> map, int elapsed) {
    final label = map['stage'] as String? ?? '';
    if (label.isEmpty || cancelling || saving) return this;
    int positive(String key) => max(0, (map[key] as num?)?.toInt() ?? 0);
    return ImportProgress(
      stage: label,
      processedMs: max(processedMs, positive('processedMs')),
      totalMs: max(totalMs, positive('totalMs')),
      elapsedMs: elapsed,
      background: map['background'] == true,
      shared: shared,
      encrypted: encrypted,
    );
  }
}
