import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../ai/local_minutes.dart';
import '../ai/text_endpoint.dart' show ProcessingFailure;
import '../markdown_reader.dart';
import '../models.dart';
import '../platforms/apple_minutes.dart';
import '../platforms/bridge.dart' show isBrowser;
import '../store.dart';

/// Every screen starts hidden until iOS confirms readiness. Never reuse a
/// pre-background result after the user returns from system settings.
class LocalMinutesAvailability extends ValueNotifier<AppleMinutesStatus?> {
  LocalMinutesAvailability() : super(null) {
    if (!isIOS) return;
    _changes = AppleMinutesModel.availabilityChanges.listen((_) => _refresh());
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _refresh();
  }

  StreamSubscription<void>? _changes;
  AppLifecycleListener? _lifecycle;
  int _revision = 0;

  bool get isIOS => !isBrowser && defaultTargetPlatform == TargetPlatform.iOS;
  bool get ready => value == AppleMinutesStatus.available;

  Future<void> _refresh() async {
    final revision = ++_revision;
    value = null;
    final status = await AppleMinutesModel.availability();
    if (_revision == revision) value = status;
  }

  @override
  void dispose() {
    _revision++;
    _changes?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }
}

class LocalMinutesDiagnosticsButton extends StatelessWidget {
  const LocalMinutesDiagnosticsButton({super.key});

  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.info_outline_rounded, size: 18),
    label: const Text('查看诊断日志'),
    onPressed: () => showDialog<void>(
      context: context,
      builder: (_) => const _DiagnosticsDialog(),
    ),
  );
}

class _DiagnosticsDialog extends StatefulWidget {
  const _DiagnosticsDialog();

  @override
  State<_DiagnosticsDialog> createState() => _DiagnosticsDialogState();
}

class _DiagnosticsDialogState extends State<_DiagnosticsDialog> {
  final _report = AppleMinutesModel.diagnostics();
  String? _feedback;

  Future<void> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) setState(() => _feedback = '日志已复制');
    } catch (_) {
      if (mounted) setState(() => _feedback = '复制失败，请长按日志手动复制');
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _report,
    builder: (context, snapshot) => AlertDialog(
      scrollable: true,
      title: const Text('本机纪要诊断日志'),
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('包含机型、版本、语言、地区和近期模型状态，不含会议内容、提示词或密钥。日志不会自动发送。'),
            const SizedBox(height: 12),
            if (snapshot.data case final text?)
              SelectableText(text, style: Theme.of(context).textTheme.bodySmall)
            else
              Text(snapshot.hasError ? '无法读取诊断日志' : '正在检查本机模型…'),
          ],
        ),
      ),
      actions: [
        if (_feedback != null) Text(_feedback!),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (snapshot.data case final text?)
          FilledButton(onPressed: () => _copy(text), child: const Text('复制日志')),
      ],
    ),
  );
}

Future<void> showLocalMinutes(BuildContext context, Meeting meeting) async {
  final draft = await showDialog<LocalMinutesDraft>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _LocalProgress(meeting),
  );
  if (draft != null && context.mounted && store.meetings.contains(meeting)) {
    await showMarkdownDocument(context, meeting, generated: draft);
  }
}

class _LocalProgress extends StatefulWidget {
  const _LocalProgress(this.meeting);
  final Meeting meeting;

  @override
  State<_LocalProgress> createState() => _LocalProgressState();
}

class _LocalProgressState extends State<_LocalProgress> {
  final _job = LocalMinutesJob(AppleMinutesModel(newId()));
  String _stage = '正在读取逐字稿';
  String? _error;
  bool _running = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    if (!mounted || !_running) return;
    try {
      final draft = await store.generateLocalMinutes(widget.meeting, _job, (
        stage,
      ) {
        if (mounted && _running) setState(() => _stage = stage);
      });
      if (!mounted || !_running) return;
      _running = false;
      Navigator.pop(context, draft);
    } catch (error) {
      if (!mounted || !_running) return;
      _running = false;
      setState(
        () => _error = error is ProcessingFailure
            ? error.message
            : '本机生成未完成，请稍后重试。',
      );
    }
  }

  void _cancel() {
    if (!_running) return;
    _running = false;
    _job.cancel();
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<LocalMinutesDraft>(
    onPopInvokedWithResult: (popped, _) {
      if (popped) _cancel();
    },
    child: AlertDialog(
      scrollable: true,
      title: const Text('本机生成纪要'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error == null) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 16),
          ],
          Text(_error ?? _stage),
          const SizedBox(height: 8),
          Text(
            _error == null
                ? '使用 Apple 智能，不上传文字。请保持声笺在前台。'
                : '未上传文字，逐字稿和原纪要已保留。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        if (_error != null) const LocalMinutesDiagnosticsButton(),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_error == null ? '取消生成' : '知道了'),
        ),
      ],
    ),
  );
}
