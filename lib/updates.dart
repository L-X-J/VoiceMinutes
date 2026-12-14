import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'store.dart';

const _repo = 'L-X-J/VoiceMinutes';
const _releases = 'https://github.com/$_repo/releases';
const fallbackAppInfo = (version: '1.1.1', build: 10, arm64: false);
final _version = RegExp(
  r'^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$',
);
typedef InstalledAppInfo = ({String version, int build, bool arm64});

Future<InstalledAppInfo> installedAppInfo() async {
  try {
    final app = await audio
        .invokeMapMethod<String, dynamic>('appVersion')
        .timeout(const Duration(seconds: 2));
    if (app != null && _version.hasMatch(app['version'] as String)) {
      return (
        version: app['version'] as String,
        build: app['build'] as int,
        arm64: app['arm64'] == true,
      );
    }
  } catch (_) {
    // Method channel is unavailable in desktop previews and widget tests.
  }
  return fallbackAppInfo;
}

/// Use only the repository's canonical tag and asset links. No remote HTML
/// or release body is rendered in the app.
class AppRelease {
  const AppRelease._(this.version, this.page, this.apk);
  final String version;
  final Uri page;
  final Uri? apk;

  bool isNewerThan(String current) {
    if (!_version.hasMatch(current)) return false;
    final old = current.split('.');
    final next = version.split('.');
    for (var i = 0; i < 3; i++) {
      final diff = int.parse(next[i]) - int.parse(old[i]);
      if (diff != 0) return diff > 0;
    }
    return false;
  }

  static AppRelease parse(Map<String, dynamic> data, {required bool arm64}) {
    final tag = data['tag_name'];
    if (tag is! String ||
        data['draft'] != false ||
        data['prerelease'] != false) {
      throw const FormatException();
    }
    final version = tag.startsWith('v') ? tag.substring(1) : tag;
    if (!_version.hasMatch(version)) throw const FormatException();
    final page = Uri.parse('$_releases/tag/$tag');
    if (data['html_url'] != page.toString()) throw const FormatException();
    final assets = data['assets'];
    if (assets is List) {
      for (final suffix in [if (arm64) '-arm64', '']) {
        final name = 'VoiceMinutes-$version$suffix.apk';
        final url = Uri.parse('$_releases/download/$tag/$name');
        if (assets.whereType<Map>().any(
          (a) =>
              a['state'] == 'uploaded' &&
              a['name'] == name &&
              a['browser_download_url'] == url.toString(),
        )) {
          return AppRelease._(version, page, url);
        }
      }
    }
    return AppRelease._(version, page, null);
  }

  static Future<AppRelease> fetch({required bool arm64}) async {
    final client = http.Client();
    Future<AppRelease> read() async {
      final request =
          http.Request(
              'GET',
              Uri.https('api.github.com', '/repos/$_repo/releases/latest'),
            )
            ..followRedirects = false
            ..headers.addAll({
              'Accept': 'application/vnd.github+json',
              'User-Agent': 'VoiceMinutes-Android',
            });
      final response = await client.send(request);
      if (response.statusCode != 200) throw const FormatException();
      final bytes = <int>[];
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > 1024 * 1024) {
          throw const FormatException();
        }
        bytes.addAll(chunk);
      }
      return parse(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
        arm64: arm64,
      );
    }

    try {
      return await read().timeout(const Duration(seconds: 8));
    } finally {
      client.close();
    }
  }
}

Future<void> _open(BuildContext context, Uri url) async {
  try {
    if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
  } catch (_) {
    // Fall back to a selectable link if a browser is missing.
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('请复制链接到浏览器'),
      content: SelectableText(url.toString()),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('关闭')),
      ],
    ),
  );
}

bool _visible(BuildContext context) =>
    context.mounted &&
    ModalRoute.of(context)?.isCurrent == true &&
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

bool get _occupied => store.recording != null || store.running || store.busy;

Future<void> checkUpdates(BuildContext context, {required bool manual}) async {
  if (!manual && (!store.autoUpdateCheck || _occupied)) return;
  final app = await installedAppInfo();
  late AppRelease release;
  try {
    release = await AppRelease.fetch(arm64: app.arm64);
  } catch (_) {
    if (manual && context.mounted && _visible(context)) {
      toast(context, '暂时无法检查更新，请检查网络或稍后重试');
    }
    return;
  }
  if (!context.mounted || !_visible(context)) return;
  if (!release.isNewerThan(app.version)) {
    if (manual) toast(context, '已是最新版本 ${app.version}');
    return;
  }
  if (!manual &&
      (!store.autoUpdateCheck || store.skippedRelease == release.version)) {
    return;
  }
  if (_occupied) {
    if (manual) toast(context, '发现新版本 ${release.version}，请结束当前任务后再更新');
    return;
  }
  final action = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('发现新版本 ${release.version}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('当前版本 ${app.version}。请先备份重要会议，下载后直接覆盖安装，保留原有数据。'),
            if (release.apk != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'page'),
                child: const Text('查看 GitHub 更新说明'),
              ),
          ],
        ),
      ),
      actions: [
        if (!manual)
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'skip'),
            child: const Text('跳过此版本'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('稍后'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(ctx, release.apk == null ? 'page' : 'apk'),
          child: Text(release.apk == null ? '前往发布页' : '下载 APK'),
        ),
      ],
    ),
  );
  if (!context.mounted || action == null) return;
  if (action == 'skip') {
    final previous = store.skippedRelease;
    store.skippedRelease = release.version;
    try {
      await store.save();
    } catch (_) {
      store.skippedRelease = previous;
      if (context.mounted) toast(context, '未能保存跳过设置，请检查存储空间');
    }
    return;
  }
  await _open(context, action == 'apk' ? release.apk! : release.page);
}

class UpdateTile extends StatefulWidget {
  const UpdateTile({super.key, this.info});

  final Future<InstalledAppInfo>? info;

  @override
  State<UpdateTile> createState() => _UpdateTileState();
}

class _UpdateTileState extends State<UpdateTile> {
  bool _checking = false, _saving = false;
  late final _info = widget.info ?? installedAppInfo();

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      await checkUpdates(context, manual: true);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _toggle(bool value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      store.autoUpdateCheck = value;
    });
    try {
      await store.save();
    } catch (_) {
      store.autoUpdateCheck = !value;
      if (mounted) toast(context, '保存失败，请检查存储空间');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    const title = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
    const note = TextStyle(fontSize: 13, height: 1.45);
    const inset = EdgeInsets.symmetric(horizontal: 16, vertical: 3);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          contentPadding: inset,
          leading: const Icon(Icons.system_update_outlined, size: 22),
          title: Text(_checking ? '正在检查更新…' : '检查更新', style: title),
          subtitle: FutureBuilder<InstalledAppInfo>(
            future: _info,
            builder: (_, snapshot) {
              final app = snapshot.data ?? fallbackAppInfo;
              return Text('当前版本 ${app.version}（${app.build}）', style: note);
            },
          ),
          trailing: _checking
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.chevron_right, size: 20),
          onTap: _checking ? null : _check,
        ),
        const Divider(indent: 54, height: 1, thickness: 0.45),
        SwitchListTile(
          contentPadding: inset,
          secondary: const Icon(Icons.update_rounded, size: 22),
          title: const Text('启动时自动检查更新', style: title),
          subtitle: const Text('访问 GitHub 获取版本信息，不会自动下载', style: note),
          value: store.autoUpdateCheck,
          onChanged: _saving ? null : _toggle,
        ),
      ],
    );
  }
}
