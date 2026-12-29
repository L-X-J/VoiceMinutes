import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show appBuildName, appBuildNumber;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'platforms/bridge.dart' show isBrowser;
import 'store.dart';

part 'ui/client_download.dart';

const _repo = 'L-X-J/VoiceMinutes';
const developerUrl = 'https://github.com/L-X-J';
const projectUrl = 'https://github.com/$_repo';
const _releases = '$projectUrl/releases';
const latestReleaseUrl = '$_releases/latest';
final fallbackAppInfo = (
  version: appBuildName ?? '0.0.0',
  build: int.tryParse(appBuildNumber ?? '') ?? 0,
  arm64: false,
);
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

typedef ReleaseAsset = ({Uri url, int? bytes});

/// Only exact matches for the repository's canonical tag and asset links are
/// actionable. Release notes can supply plain text, never markup or URLs.
class AppRelease {
  const AppRelease._({
    required this.version,
    required this.page,
    required this.publishedAt,
    required this.summary,
    required this.arm64Apk,
    required this.universalApk,
    required this.checksums,
    required this.apk,
  });
  final String version;
  final Uri page;
  final DateTime? publishedAt;
  final String summary;
  final ReleaseAsset? arm64Apk, universalApk, checksums;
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
    ReleaseAsset? find(String name) {
      if (assets is! List) return null;
      final url = Uri.parse('$_releases/download/$tag/$name');
      for (final item in assets.whereType<Map>()) {
        if (item['state'] != 'uploaded' ||
            item['name'] != name ||
            item['browser_download_url'] != url.toString()) {
          continue;
        }
        final bytes = item['size'];
        if (bytes != null && (bytes is! int || bytes <= 0)) continue;
        return (url: url, bytes: bytes as int?);
      }
      return null;
    }

    final arm = find('VoiceMinutes-$version-arm64.apk');
    final universal = find('VoiceMinutes-$version.apk');
    final date = data['published_at'];
    final body = data['body'];
    final summary = body is String
        ? const LineSplitter()
              .convert(body)
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty && !line.startsWith('#'))
              .firstOrNull
        : null;
    return AppRelease._(
      version: version,
      page: page,
      publishedAt: date is String ? DateTime.tryParse(date) : null,
      summary: summary == null || summary.contains(RegExp(r'[<>\[\]]|://'))
          ? ''
          : summary.replaceAll('**', '').characters.take(160).toString(),
      arm64Apk: arm,
      universalApk: universal,
      checksums: find('SHA256SUMS'),
      apk: (arm64 ? arm ?? universal : universal)?.url,
    );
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
              if (!isBrowser) 'User-Agent': 'VoiceMinutes',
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

Future<void> openExternalLink(BuildContext context, Uri url) async {
  if (url.scheme != 'https' || url.host.isEmpty || url.userInfo.isNotEmpty) {
    throw ArgumentError('需要可信的 HTTPS 链接');
  }
  try {
    if (await launchUrl(
      url,
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_blank',
    )) {
      return;
    }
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
bool _android(BuildContext context) =>
    !isBrowser && Theme.of(context).platform == TargetPlatform.android;

Future<void> checkUpdates(BuildContext context, {required bool manual}) async {
  final android = _android(context);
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
  if (!android) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('发现新版本 ${release.version}'),
        content: Text(
          isBrowser
              ? '当前版本 ${app.version}。请在录音、处理和编辑完成后再刷新网页。'
              : '当前版本 ${app.version}。可在 GitHub 查看项目更新说明。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () => openExternalLink(ctx, release.page),
            child: const Text('查看更新说明'),
          ),
        ],
      ),
    );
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
  await openExternalLink(
    context,
    action == 'apk' ? release.apk! : release.page,
  );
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
        if (_android(context)) ...[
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
      ],
    );
  }
}
