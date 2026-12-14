import 'package:material_ui/material_ui.dart';

import 'platforms/bridge.dart' show isBrowser;

IconData _lock(bool encrypted) =>
    encrypted ? Icons.lock_outline_rounded : Icons.lock_open_rounded;

/// The current file's mode is independent of the preference for future files.
class AudioStorageLabel extends StatelessWidget {
  const AudioStorageLabel({required this.encrypted, super.key});
  final bool encrypted;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final color = encrypted ? c.primary : c.error;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(_lock(encrypted), size: 15, color: color),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            encrypted ? '本机加密保存' : '本机未加密',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class AudioEncryptionToggle extends StatelessWidget {
  const AudioEncryptionToggle({
    required this.encrypted,
    required this.onChanged,
    this.shared = false,
    super.key,
  });
  final bool encrypted, shared;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final color = encrypted ? c.primary : c.error;
    return Material(
      color: Colors.transparent,
      child: SwitchListTile(
        value: encrypted,
        onChanged: onChanged,
        contentPadding: EdgeInsets.zero,
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Row(
          children: [
            Icon(_lock(encrypted), color: color, size: 17),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                shared ? '本次导入加密' : '本机录音加密',
                style: TextStyle(
                  color: color,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        subtitle: Text(
          shared
              ? '不改变默认设置'
              : encrypted
              ? '适用于新录音和导入文件'
              : '新录音和导入文件将明文保存',
          style: TextStyle(color: c.onSurfaceVariant, fontSize: 12),
        ),
      ),
    );
  }
}

/// Null cancels the share. Both true and false explicitly accept the import.
Future<bool?> chooseSharedAudio(
  BuildContext context, {
  required bool encrypted,
  required bool autoProcess,
  String textDestination = '阿里云百炼',
}) => showDialog<bool>(
  context: context,
  builder: (context) => StatefulBuilder(
    builder: (context, setState) => AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      scrollable: true,
      title: const Text('导入分享的录音？'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('请确认已获得录音及处理授权。声笺将保存录音副本，原文件不变。'),
          const SizedBox(height: 12),
          AudioEncryptionToggle(
            shared: true,
            encrypted: encrypted,
            onChanged: (value) => setState(() => encrypted = value),
          ),
          const SizedBox(height: 6),
          if (!encrypted) ...[
            Text(
              isBrowser
                  ? '能访问该浏览器站点数据的人可直接读取未加密音频。'
                  : '能访问应用私有目录的人可直接读取音频。关闭只省去加密步骤，解码和转换格式仍需时间。',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const SizedBox(height: 8),
          ],
          Text(
            autoProcess
                ? '导入后自动将音频发送至百炼，文字发往$textDestination，按量计费。'
                : '本次仅导入本机，不会自动上传至百炼。',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, encrypted),
          child: Text(encrypted ? '导入' : '不加密导入'),
        ),
      ],
    ),
  ),
);
