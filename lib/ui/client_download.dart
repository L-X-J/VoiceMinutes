part of '../updates.dart';

// Only opened on demand. Share an in-flight lookup across dialog reopenings,
// and cache verified assets in memory for a short time to limit API traffic.
class DownloadCatalog {
  DownloadCatalog({this.now = DateTime.now});

  final DateTime Function() now;
  DateTime? _expires;
  Future<AppRelease>? _request;

  Future<AppRelease> latest() {
    if (_request != null && now().isBefore(_expires!)) return _request!;
    _expires = now().add(const Duration(seconds: 15));
    return _request = _fetch();
  }

  Future<AppRelease> _fetch() async {
    final release = await AppRelease.fetch(arm64: true);
    // During a rollout, a stale response for the previous app version must
    // not offer a downgrade. Always leave the canonical latest page reachable.
    if (release.apk == null ||
        (release.version != fallbackAppInfo.version &&
            !release.isNewerThan(fallbackAppInfo.version))) {
      throw const FormatException();
    }
    _expires = now().add(const Duration(minutes: 5));
    return release;
  }
}

final _downloads = DownloadCatalog();

class ClientDownloadButton extends StatelessWidget {
  const ClientDownloadButton({super.key, this.compact = false, this.catalog});
  final bool compact;
  final DownloadCatalog? catalog;

  @override
  Widget build(BuildContext context) {
    void open() {
      if (ModalRoute.isCurrentOf(context) != true) return;
      showDialog<void>(
        context: context,
        builder: (_) => _DownloadDialog(catalog ?? _downloads),
      );
    }

    const icon = Icon(Icons.file_download_outlined);
    return compact
        ? IconButton(tooltip: '客户端下载', onPressed: open, icon: icon)
        : TextButton.icon(
            onPressed: open,
            icon: icon,
            label: const Text('客户端下载'),
          );
  }
}

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog(this.catalog);
  final DownloadCatalog catalog;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  late final _release = widget.catalog.latest();

  Widget _downloadsFor(BuildContext context, AppRelease release) {
    final theme = Theme.of(context);
    final note = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final date = release.publishedAt
        ?.toLocal()
        .toIso8601String()
        .split('T')
        .first;
    Widget option(ReleaseAsset asset, {required bool arm}) {
      final bytes = asset.bytes;
      final size = bytes == null
          ? ''
          : '   ·   ${(bytes / 1048576).toStringAsFixed(1)} MiB';
      void download() => openExternalLink(context, asset.url);
      return Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (arm)
              FilledButton.icon(
                onPressed: download,
                icon: const Icon(Icons.download_rounded, size: 20),
                label: const Text('下载 ARM64 推荐版', textAlign: TextAlign.center),
              )
            else
              OutlinedButton.icon(
                onPressed: download,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(56, 48),
                ),
                icon: const Icon(Icons.download_rounded, size: 20),
                label: const Text('下载通用版', textAlign: TextAlign.center),
              ),
            const SizedBox(height: 6),
            Text(
              '${arm ? "适用于大多数新款 Android 手机" : "不确定设备架构时选此版本"}$size',
              textAlign: TextAlign.center,
              style: note,
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(Icons.android_rounded, color: theme.colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Wrap(
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text(
                    'Android   ·   最新版 ${release.version}',
                    style: theme.textTheme.titleMedium,
                  ),
                  if (date != null) Text(date, style: note),
                ],
              ),
            ),
          ],
        ),
        if (release.summary.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            release.summary,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        if (release.arm64Apk case final asset?) option(asset, arm: true),
        if (release.universalApk case final asset?) option(asset, arm: false),
        const SizedBox(height: 18),
        const Divider(height: 1),
        const SizedBox(height: 6),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            TextButton(
              onPressed: () => openExternalLink(context, release.page),
              child: const Text('更新说明'),
            ),
            if (release.checksums case final sums?)
              TextButton(
                onPressed: () => openExternalLink(context, sums.url),
                child: const Text('SHA256SUMS'),
              ),
            TextButton.icon(
              onPressed: () => openExternalLink(context, Uri.parse(_releases)),
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('全部发布版本'),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Dialog(
      backgroundColor: theme.colorScheme.surface,
      insetPadding: const EdgeInsets.all(16),
      constraints: const BoxConstraints(maxWidth: 472),
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '下载声笺客户端',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭下载窗口',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FutureBuilder<AppRelease>(
              future: _release,
              builder: (context, result) {
                if (result.data case final release?) {
                  return _downloadsFor(context, release);
                }
                if (result.hasError) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        '暂时无法获取 Android 安装包信息，请在 GitHub 最新正式版的附件中查找 APK。',
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        onPressed: () => openExternalLink(
                          context,
                          Uri.parse(latestReleaseUrl),
                        ),
                        icon: const Icon(Icons.open_in_new, size: 18),
                        label: const Text('查看最新正式版'),
                      ),
                    ],
                  );
                }
                return const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('正在获取 Android 最新正式版…'),
                    SizedBox(height: 18),
                    LinearProgressIndicator(),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
