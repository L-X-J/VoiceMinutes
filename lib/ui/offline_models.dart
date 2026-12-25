import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../ai/offline_models.dart';
import '../store.dart';

String _mb(int value) => (value / 1e6).toStringAsFixed(1);

extension ModelPresentation on OfflineModels {
  String get sizes => total == 0
      ? '正在检查模型和可用空间'
      : '下载 ${_mb(total)} MB  ·  安装后 ${_mb(installed)} MB';

  String get _current => switch (file) {
    'x-asr' => '语音识别模型',
    'nemotron' => '发言人区分模型',
    _ => '离线模型',
  };

  String get label => switch (state) {
    ModelState.inspecting => '正在检查模型和可用空间',
    ModelState.idle => '尚未下载',
    ModelState.waitingWifi => '等待 Wi-Fi',
    ModelState.waitingNetwork => '等待网络恢复',
    ModelState.queued => '等待系统开始下载',
    ModelState.downloading => '正在下载$_current',
    ModelState.retrying => '正在重试下载${retry > 0 ? ' · 第 $retry 次' : ''}',
    ModelState.switching => '正在切换到 GitHub 备用源',
    ModelState.verifying => '正在校验$_current包',
    ModelState.downloaded => '文件已下载，正在准备安装',
    ModelState.extracting => '正在解压$_current',
    ModelState.checking => '正在检查模型文件',
    ModelState.ready => '离线转写已就绪',
    ModelState.failed => '模型准备失败',
    ModelState.cancelled => '已取消下载',
  };

  String get percent => fraction == null ? '' : '${(fraction! * 100).floor()}%';
  String get subtitle {
    if (state == ModelState.failed) {
      return error.isEmpty ? '请检查网络和可用空间后重试' : error;
    }
    if (ready) return '已安装 ${_mb(installed)} MB · 可在会议详情离线转写';
    if (!active) return sizes;
    if (state == ModelState.checking) {
      return '已通过 ${((fraction ?? 0) * 5).round()} / 5 项检查';
    }
    if (state == ModelState.extracting) {
      return '${_mb(((fraction ?? 0) * installed).round())} / ${_mb(installed)} MB';
    }
    final amount = '${_mb(bytes)} / ${_mb(total)} MB';
    if (speed case final rate? when rate > 0 && bytes < total) {
      final left = ((total - bytes) / rate).ceil();
      final eta = left >= 60 ? '${(left / 60).ceil()} 分钟' : '$left 秒';
      final pace = rate < 1e6
          ? '${(rate / 1000).ceil()} KB'
          : '${_mb(rate.round())} MB';
      return '$amount · $pace/s\n预计还需 $eta';
    }
    return amount;
  }
}

enum IntroChoice { download, settings }

Future<IntroChoice?> showOfflineIntro(
  BuildContext context, {
  required bool automatic,
}) => showDialog<IntroChoice>(
  context: context,
  builder: (ctx) {
    final cs = Theme.of(ctx).colorScheme;
    Widget line(IconData icon, String note) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: cs.primary, size: 21),
          const SizedBox(width: 10),
          Expanded(child: Text(note)),
        ],
      ),
    );
    return AlertDialog(
      scrollable: true,
      title: const Text('试试离线转写'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          line(Icons.lock_outline_rounded, '选择离线转写时，录音留在本机，隐私更有保障。'),
          line(Icons.offline_bolt_outlined, '免费，无需密钥。下载一次，断网也能转写和区分发言人。'),
          line(Icons.fact_check_outlined, '准确率可能低于在线转写，建议核对逐字稿。'),
          Text(
            offlineModels.sizes,
            style: TextStyle(color: cs.primary, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          const Text(
            '默认仅用 Wi-Fi。稍后也可从设置或会议详情下载。',
            style: TextStyle(fontSize: 13),
          ),
          if (automatic) ...[
            const Divider(height: 24),
            const Text('「自动转写与生成纪要」已开启，新录音仍可能自动上传并计费。下载不会更改此设置。'),
            TextButton(
              onPressed: () => Navigator.pop(ctx, IntroChoice.settings),
              child: const Text('去设置'),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('暂不下载'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, IntroChoice.download),
          child: const Text('下载模型'),
        ),
      ],
    );
  },
);

({ModalRoute<dynamic>? owner, Completer<void> closed})? _sheet;

/// Only a progress sheet opened from this route may defer its auto-start.
Future<void>? modelProgressClosedFor(BuildContext context) {
  final sheet = _sheet;
  if (sheet == null ||
      sheet.owner == null ||
      sheet.owner != ModalRoute.of(context)) {
    return null;
  }
  return sheet.closed.future;
}

Future<void> showModelProgress(
  BuildContext context, {
  bool journal = false,
}) async {
  if (_sheet != null) return;
  final closed = Completer<void>();
  _sheet = (owner: ModalRoute.of(context), closed: closed);
  try {
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: ListenableBuilder(
            listenable: offlineModels,
            builder: (context, _) {
              final models = offlineModels;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('离线转写模型', style: Theme.of(ctx).textTheme.titleLarge),
                  const SizedBox(height: 20),
                  modelProgress(context),
                  const SizedBox(height: 16),
                  if (journal)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text('每日记录只使用本机转写，不区分发言人。普通会议的自动上传设置不影响每日记录。'),
                    ),
                  if (models.active) ...[
                    if (models.canCancel) ...[
                      Text(
                        '${models.source == 'fallback' ? 'GitHub' : 'Cloudflare R2'} · ${models.cellular ? '本次允许移动网络' : '仅 Wi-Fi'}',
                      ),
                      const SizedBox(height: 8),
                      const Text('切到后台仍可下载。若需重新下载当前文件，会保留已校验的模型包。'),
                    ] else
                      const Text('请等待安装完成。若系统暂停准备过程，回到应用后会继续。'),
                  ] else if (models.canStart) ...[
                    const Text('下载后可在本机免费转写，无需密钥。准确率可能低于在线转写。安装还需临时空间。'),
                    if (store.auto && !journal)
                      const Text('自动转写与生成纪要已开启，新录音仍可能上传并计费。'),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      icon: const Icon(Icons.download_rounded),
                      onPressed: models.start,
                      label: Text(
                        models.state == ModelState.failed
                            ? '重试'
                            : '使用 Wi-Fi 下载',
                      ),
                    ),
                  ] else if (models.ready && !journal)
                    const Text('X-ASR 识别语音，Nemotron 区分发言人。云端生成纪要需单独确认发送文字。'),
                  if (models.canAllow)
                    TextButton(
                      onPressed: () async {
                        final generation = models.generation;
                        final accepted = await confirm(
                          ctx,
                          '允许本次使用移动网络？',
                          '模型共 ${_mb(models.total)} MB，重试可能产生额外流量。授权只对本次下载有效。',
                          '本次允许',
                        );
                        if (accepted &&
                            generation == models.generation &&
                            models.canAllow) {
                          await models.allowCellular();
                        }
                      },
                      child: const Text('本次允许使用移动网络'),
                    ),
                  if (models.canCancel)
                    TextButton(
                      onPressed: models.cancel,
                      child: const Text('取消下载'),
                    ),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(models.active ? '收起进度' : '关闭'),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  } finally {
    _sheet = null;
    closed.complete();
  }
}

/// Parent listens to the shared job, so the same content works in a sheet,
/// a detail card, and the compact home summary.
Widget modelProgress(BuildContext context) {
  final models = offlineModels;
  final colors = Theme.of(context).colorScheme;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              models.label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (models.fraction != null && !models.ready)
            Text(models.percent, style: TextStyle(color: colors.primary)),
        ],
      ),
      if (models.active || models.state == ModelState.inspecting)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: LinearProgressIndicator(
            value: models.fraction,
            borderRadius: BorderRadius.circular(8),
            minHeight: 6,
          ),
        )
      else
        const SizedBox(height: 4),
      Text(
        models.subtitle,
        style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
      ),
    ],
  );
}

class ModelSummary extends StatelessWidget {
  const ModelSummary({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: offlineModels,
    builder: (context, _) {
      if (!offlineModels.active && offlineModels.state != ModelState.failed) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Card(
          child: ListTile(
            onTap: () => showModelProgress(context),
            title: modelProgress(context),
            trailing: const Icon(Icons.chevron_right_rounded),
          ),
        ),
      );
    },
  );
}
