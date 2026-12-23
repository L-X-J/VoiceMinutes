import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'platforms/bridge.dart' show isBrowser;

import 'ai/bailian.dart';
import 'ai/offline_models.dart';
import 'model_settings.dart';
import 'models.dart';
import 'onboarding.dart';
import 'updates.dart';
import 'pipeline.dart';
import 'store.dart';
import 'ui/desktop_window.dart';
import 'ui/offline_models.dart';
import 'ui/settings_guard.dart';

part 'ui/settings_window.dart';
part 'ui/minute_settings.dart';

const _docs = 'https://help.aliyun.com/zh/model-studio/';
const _console = 'https://bailian.console.aliyun.com/cn-beijing/';
const _themeNames = {
  ThemeMode.system: '跟随系统',
  ThemeMode.light: '浅色',
  ThemeMode.dark: '深色',
};
const _insets = EdgeInsets.fromLTRB(18, 10, 18, 32);

Color _accent(BuildContext c) => Theme.of(c).brightness == Brightness.dark
    ? const Color(0xff68dec8)
    : const Color(0xff006d5d);

Future<void> _open(BuildContext context, String url) =>
    openExternalLink(context, Uri.parse(url));

bool _registered = false;
void _registerLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    for (final (names, path) in const [
      (['VoiceMinutes'], 'LICENSE'),
      (['Noto Sans SC'], 'assets/fonts/OFL.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks(
        names,
        await rootBundle.loadString(path),
      );
    }
    if (supportsOfflineModels) {
      for (final (name, file) in const [
        ('X-ASR', 'x-asr'),
        ('Nemotron 3 Diarization', 'nemotron-3-diarization'),
      ]) {
        final base = 'assets/offline_asr/$file';
        yield LicenseEntryWithLineBreaks(
          [name],
          '${await rootBundle.loadString('$base.NOTICE')}\n${await rootBundle.loadString('$base.LICENSE')}',
        );
      }
    }
  });
}

Widget _panel(BuildContext context, List<Widget> children) => Material(
  color: Theme.of(context).colorScheme.surface,
  borderRadius: BorderRadius.circular(18),
  clipBehavior: Clip.antiAlias,
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: children,
  ),
);

Widget _section(BuildContext c, String title) => Padding(
  padding: const EdgeInsets.fromLTRB(4, 22, 0, 10),
  child: Text(
    title,
    style: Theme.of(c).textTheme.labelLarge?.copyWith(
      fontWeight: FontWeight.w600,
      color: Theme.of(c).colorScheme.onSurfaceVariant,
    ),
  ),
);

Widget _row(
  IconData icon,
  String label,
  VoidCallback? tap, {
  String? note,
  Widget? end,
}) => ListTile(
  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
  leading: Icon(icon, size: 22),
  title: Text(
    label,
    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
  ),
  subtitle: note == null
      ? null
      : Text(note, style: const TextStyle(fontSize: 13, height: 1.45)),
  trailing: end ?? const Icon(Icons.chevron_right, size: 20),
  onTap: tap,
  enabled: tap != null,
);

Widget _divider() => const Divider(indent: 54, height: 1, thickness: 0.45);

Future<void> _show(BuildContext context, Widget page) =>
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));

class _Overview extends StatefulWidget {
  const _Overview({
    required this.category,
    required this.info,
    required this.select,
    required this.close,
  });
  final _Category? category;
  final Future<InstalledAppInfo> info;
  final ValueChanged<_Category> select;
  final VoidCallback close;

  @override
  State<_Overview> createState() => _OverviewState();
}

class _OverviewState extends State<_Overview> {
  bool _backingUp = false;
  Future<InstalledAppInfo> get _appInfo => widget.info;

  Future<void> _theme() async {
    final mode = await showModalBottomSheet<ThemeMode>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in _themeNames.entries)
              ListTile(
                title: Text(entry.value),
                trailing: store.theme == entry.key
                    ? Icon(Icons.check_rounded, color: _accent(ctx))
                    : null,
                onTap: () => Navigator.pop(ctx, entry.key),
              ),
          ],
        ),
      ),
    );
    if (mode == null || !mounted) return;
    final old = store.theme;
    store.theme = mode;
    try {
      await store.save();
    } catch (_) {
      store.theme = old;
      if (mounted) {
        setState(() {});
        toast(context, '外观设置未保存，请稍后重试');
      }
    }
  }

  Future<void> _uploadCompression(bool enabled) async {
    if (store.changingUpload || store.compressLongAudio == enabled) return;
    if (!enabled &&
        !await confirm(
          context,
          '默认直接上传 WAV？',
          '5 至 120 分钟的文件转写将跳过 AAC 压缩。每小时上传量从约 22 MB 增至约 115.2 MB，慢网下可能更耗时。\n\n'
              '自动处理也会使用此设置。手动处理时可单独选择。本机录音和加密设置不变。',
          '改用 WAV',
        )) {
      return;
    }
    if (!mounted) return;
    try {
      await store.setCompressLongAudio(enabled);
    } catch (_) {
      if (mounted) toast(context, '未能保存上传方式，已保留原设置');
    }
  }

  Future<void> _auto(bool enabled) async {
    if (enabled && store.key.isEmpty) {
      if (await confirm(
            context,
            '先连接阿里云百炼',
            '请先设置自己的 API Key，再开启自动处理。',
            '去设置',
          ) &&
          mounted) {
        widget.select(_Category.key);
      }
      return;
    }
    if (enabled && !store.canWriteMinutes) {
      toast(context, '请先在模型与费用中验证文字服务密钥');
      return;
    }
    if (enabled &&
        !await confirm(
          context,
          '开启自动处理？',
          '录音结束或导入成功后，声笺会自动将录音发至阿里云百炼，文字发至${store.textDestination}（${store.textEndpoint.model}），按所选模型计费。默认生成${store.defaultMinuteMode.label}，自由 Markdown 会发送系统提示词和发言人显示名。文件转写使用百炼临时存储，音频链接有效期 48 小时。请确保已获得参会者授权。可随时在此关闭。'
              '${supportsUploadChoice && !store.compressLongAudio ? '\n\n当前默认直接上传 WAV，每小时约 115.2 MB。' : ''}',
          '同意并开启',
        )) {
      return;
    }
    if (!mounted) return;
    final old = store.auto;
    store.auto = enabled;
    try {
      await store.save();
    } catch (_) {
      store.auto = old;
      if (mounted) {
        setState(() {});
        toast(context, '未能保存自动处理设置');
      }
    }
  }

  Future<void> _backup(bool restore) async {
    if (_backingUp) return;
    if (store.busy || store.running || store.recording != null) {
      toast(context, '请先结束录音或等待处理任务完成');
      return;
    }
    final password = await showDialog<String>(
      context: context,
      builder: (_) => _PasswordDialog(restore: restore),
    );
    if (password == null || !mounted) return;
    setState(() => _backingUp = true);
    try {
      final old = store.meetings.length;
      final ok = await store.backup(password, restore: restore);
      if (mounted && ok) {
        toast(
          context,
          restore
              ? '恢复完成，新增 ${store.meetings.length - old} 场会议'
              : isBrowser
              ? '已生成加密备份，请核对下载文件'
              : '加密备份已保存',
        );
      }
    } catch (_) {
      if (mounted) {
        toast(
          context,
          restore ? '恢复失败，请检查密码、备份文件和剩余空间' : '备份失败，请检查存储空间和文件访问权限',
        );
      }
    } finally {
      if (mounted) setState(() => _backingUp = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final connected = store.key.isNotEmpty;
      final colors = Theme.of(context).colorScheme;
      final category = widget.category;
      final narrow = category == null;
      final general = narrow || category == _Category.general;
      final recording = narrow || category == _Category.recording;
      final backup = narrow || category == _Category.backup;
      final about = narrow || category == _Category.about;
      return Scaffold(
        appBar: AppBar(
          leading: narrow ? BackButton(onPressed: widget.close) : null,
          automaticallyImplyLeading: !narrow,
          title: Text(category?.label ?? '设置'),
        ),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: _insets,
            children: [
              if (general || about)
                _panel(context, [
                  ListTile(
                    contentPadding: const EdgeInsets.all(16),
                    leading: Image.asset(
                      'assets/branding/icon-rounded.png',
                      cacheWidth: 152,
                      width: 52,
                      height: 52,
                    ),
                    title: const Text(
                      '声笺',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: FutureBuilder<InstalledAppInfo>(
                      future: _appInfo,
                      builder: (_, snapshot) {
                        final info = snapshot.data ?? fallbackAppInfo;
                        return Text(
                          'VoiceMinutes   ·   v${info.version}+${info.build}',
                        );
                      },
                    ),
                  ),
                ]),
              if (general) _section(context, '智能处理'),
              if (general)
                _panel(context, [
                  if (narrow) ...[
                    _row(
                      Icons.key_rounded,
                      '阿里云百炼',
                      () => widget.select(_Category.key),
                      note: connected
                          ? (isBrowser
                                ? '当前页面已配置 API Key'
                                : '已保存 API Key   ·   北京地域')
                          : '获取 API Key，连接转写与纪要服务',
                      end: Icon(
                        connected
                            ? Icons.verified_user_outlined
                            : Icons.chevron_right,
                        color: connected ? _accent(context) : null,
                        size: 21,
                      ),
                    ),
                    _divider(),
                    _row(
                      Icons.tune_rounded,
                      '模型与费用',
                      () => widget.select(_Category.models),
                      note:
                          '${store.asrModel}\n${store.textEndpoint.model} · ${store.textEndpoint.effortLabel}',
                    ),
                    _divider(),
                    _row(
                      Icons.article_outlined,
                      '纪要设置',
                      () => widget.select(_Category.minutes),
                      note:
                          '默认生成${store.defaultMinuteMode.label} · 编辑 Markdown 系统提示词',
                    ),
                    _divider(),
                  ],
                  _row(
                    Icons.auto_awesome_outlined,
                    '自动转写与生成纪要',
                    () => _auto(!store.auto),
                    note:
                        '自动上传语音和文字，按用量计费。默认生成${store.defaultMinuteMode.label}',
                    end: Switch(
                      value: store.auto,
                      onChanged: _auto,
                      activeTrackColor: _accent(context),
                    ),
                  ),
                  if (supportsOfflineModels) ...[
                    _divider(),
                    ListenableBuilder(
                      listenable: offlineModels,
                      builder: (context, _) => _row(
                        Icons.offline_bolt_outlined,
                        '离线转写模型',
                        () => showModelProgress(context),
                        note:
                            '${offlineModels.label} ${offlineModels.percent}\n${offlineModels.subtitle}',
                      ),
                    ),
                  ],
                ]),
              if (recording || backup)
                _section(context, isBrowser ? '浏览器数据' : '本机数据'),
              if (isBrowser && (recording || backup))
                const Padding(
                  padding: EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: Text(
                    '会议只保存在本浏览器的当前站点。无痕窗口关闭、清理网站数据或空间不足可能导致资料丢失。请定期下载加密备份。',
                  ),
                ),
              if (recording)
                _panel(context, [
                  _row(
                    store.encryptAudio
                        ? Icons.lock_outline_rounded
                        : Icons.lock_open_rounded,
                    '本机录音加密',
                    store.changingEncryption
                        ? null
                        : () => chooseAudioEncryption(
                            context,
                            !store.encryptAudio,
                          ),
                    note: store.encryptAudio
                        ? '保护新录音和导入的音频。已有会议不变'
                        : isBrowser
                        ? '新音频将明文保存在浏览器中。已有会议不变'
                        : '新音频将明文保存在应用私有目录。已有会议不变',
                    end: Switch(
                      value: store.encryptAudio,
                      onChanged: store.changingEncryption
                          ? null
                          : (value) => chooseAudioEncryption(context, value),
                      activeTrackColor: _accent(context),
                    ),
                  ),
                  if (supportsUploadChoice) ...[
                    _divider(),
                    _row(
                      Icons.cloud_upload_outlined,
                      '长录音压缩上传',
                      store.changingUpload
                          ? null
                          : () => _uploadCompression(!store.compressLongAudio),
                      note: store.compressLongAudio
                          ? '5–120 分钟文件转写默认压缩为 AAC，约 22 MB/小时。关闭可直接上传 WAV'
                          : '5–120 分钟文件转写默认直接上传 WAV，约 115.2 MB/小时',
                      end: Switch(
                        value: store.compressLongAudio,
                        onChanged: store.changingUpload
                            ? null
                            : _uploadCompression,
                        activeTrackColor: _accent(context),
                      ),
                    ),
                  ],
                ]),
              if (narrow) const SizedBox(height: 12),
              if (backup)
                _panel(context, [
                  _row(
                    Icons.lock_outline_rounded,
                    '创建加密备份',
                    _backingUp ? null : () => _backup(false),
                    note: '共 ${store.meetings.length} 场会议，不含 API Key',
                  ),
                  _divider(),
                  _row(
                    Icons.restore_rounded,
                    '从备份恢复',
                    _backingUp ? null : () => _backup(true),
                    note: '恢复的录音一律加密，跳过重复会议',
                  ),
                  if (isBrowser) ...[
                    _divider(),
                    _row(
                      Icons.cleaning_services_outlined,
                      '清除演示会议',
                      _backingUp || store.busy || store.demoIds.isEmpty
                          ? null
                          : () => confirmDemoCleanup(context),
                      note: store.demoIds.isEmpty
                          ? '当前没有内置演示会议'
                          : '保留已修改、已产生用量和无法核验的会议',
                    ),
                  ],
                  if (_backingUp) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      child: Text(
                        store.busyLabel.isNotEmpty
                            ? store.busyLabel
                            : '正在准备备份文件',
                      ),
                    ),
                    const LinearProgressIndicator(),
                  ],
                ]),
              if (about) ...[
                _section(context, '版本更新'),
                _panel(context, [UpdateTile(info: _appInfo)]),
                _section(context, '开发者与项目'),
                _panel(context, [
                  for (final (icon, title, note, link) in const [
                    (
                      Icons.person_outline_rounded,
                      '开发者 L-X-J',
                      'GitHub 个人主页',
                      developerUrl,
                    ),
                    (
                      Icons.code_rounded,
                      'GitHub 项目仓库',
                      'L-X-J/VoiceMinutes',
                      projectUrl,
                    ),
                    (
                      Icons.rocket_launch_outlined,
                      '最新正式版',
                      'GitHub Release',
                      latestReleaseUrl,
                    ),
                    (
                      Icons.feedback_outlined,
                      '问题反馈',
                      'GitHub Issues · 请勿提交密钥或会议内容',
                      '$projectUrl/issues',
                    ),
                  ]) ...[
                    if (link != developerUrl) _divider(),
                    _row(
                      icon,
                      title,
                      () => _open(context, link),
                      note: note,
                      end: const Icon(Icons.open_in_new_rounded, size: 18),
                    ),
                  ],
                ]),
              ],
              if (general || about) _section(context, '通用'),
              if (general || about)
                _panel(context, [
                  if (general)
                    _row(
                      Icons.brightness_6_outlined,
                      '外观',
                      _theme,
                      note: _themeNames[store.theme],
                    ),
                  if (narrow) _divider(),
                  if (about) ...[
                    _row(
                      Icons.explore_outlined,
                      '新手引导',
                      () => _show(
                        context,
                        Builder(
                          builder: (ctx) => OnboardingPage(
                            onFinish: () => Navigator.of(ctx).pop(),
                          ),
                        ),
                      ),
                    ),
                    _divider(),
                    _row(
                      Icons.help_outline_rounded,
                      '使用帮助',
                      () => _show(context, const _InfoPage(privacy: false)),
                    ),
                    _divider(),
                    _row(
                      Icons.privacy_tip_outlined,
                      '隐私与数据',
                      () => _show(context, const _InfoPage(privacy: true)),
                    ),
                    _divider(),
                    _row(Icons.description_outlined, '使用许可与第三方声明', () async {
                      final info = await _appInfo;
                      if (!context.mounted) return;
                      showLicensePage(
                        context: context,
                        applicationName: '声笺',
                        applicationVersion: info.version,
                        applicationIcon: Image.asset(
                          'assets/branding/icon-rounded.png',
                          cacheWidth: 120,
                          width: 40,
                        ),
                        applicationLegalese:
                            'VoiceMinutes · Sustainable Use License 1.0',
                      );
                    }),
                  ],
                ]),
              if (about)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                  child: Text(
                    '支持个人和企业内部免费使用，禁止收费转售。云端费用由所选服务商按实际用量结算。',
                    style: TextStyle(
                      height: 1.6,
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.restore});
  final bool restore;
  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final restore = widget.restore;
    return AlertDialog(
      title: Text(restore ? '恢复加密备份' : '设置备份密码'),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                restore
                    ? '从备份导入录音和会议内容，跳过重复会议。仅在未开启自动处理时填入尚未配置的纪要设置。请只恢复可信的文件。'
                    : isBrowser
                    ? '加密备份包含标准化录音、会议内容、纪要提示词和任务断点，不含 API Key。请另行下载导入的原件。请妥善保管密码，遗失后无法恢复。'
                    : '加密备份包含录音、会议内容、纪要提示词和任务断点，不含 API Key。请妥善保管密码，遗失后无法恢复。',
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _password,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: restore ? '备份密码' : '密码，至少 12 位',
                ),
                validator: (v) => v == null || v.trim().isEmpty
                    ? '请输入密码'
                    : v.length > 1024
                    ? '密码最多 1024 位'
                    : !restore && v.length < 12
                    ? '密码至少 12 位'
                    : null,
              ),
              if (!restore) ...[
                const SizedBox(height: 12),
                TextFormField(
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: '再次输入密码'),
                  validator: (v) => v == _password.text ? null : '两次输入的密码不同',
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (_form.currentState!.validate()) {
              Navigator.pop(context, _password.text);
            }
          },
          child: Text(restore ? '选择备份' : '选择保存位置'),
        ),
      ],
    );
  }
}

class KeyPage extends StatefulWidget {
  const KeyPage({super.key});
  @override
  State<KeyPage> createState() => _KeyPageState();
}

class _KeyPageState extends State<KeyPage> {
  final _key = TextEditingController();
  final _space = TextEditingController(text: store.workspace);
  final _form = GlobalKey<FormState>();
  Pipeline? _probe;
  bool _busy = false;
  bool _hidden = true;
  bool _success = false;
  String _message = '';
  String get _value => _key.text.trim().isEmpty ? store.key : _key.text.trim();
  bool get _saved => store.key.isNotEmpty;

  @override
  void dispose() {
    _probe?.cancel();
    _key.dispose();
    _space.dispose();
    super.dispose();
  }

  void _reset(String _) {
    setState(() {
      _message = '';
      _success = false;
    });
  }

  Future<void> _test() async {
    if (_busy || !_form.currentState!.validate()) return;
    if (!await confirm(
          context,
          '测试两个模型？',
          '将使用 ${store.asrModel} 和 ${store.textEndpoint.model}。向百炼发送内置短音频，向${store.textDestination}发送${store.defaultMinuteMode.label}测试文字，不会使用你的会议或自定义提示词。按实际调用计费。',
          '开始测试',
        ) ||
        !mounted) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _success = false;
      _message = '';
    });
    try {
      final probe = Pipeline(
        key: _value,
        workspace: _space.text.trim(),
        asrModel: store.asrModel,
        textModel: store.textModel,
        textEndpoint: store.textEndpoint,
        textKey: store.textKey,
      );
      _probe = probe;
      await probe.test(
        markdown: store.defaultMinuteMode == MinuteMode.markdown,
      );
      _success = true;
      _message = '转写和纪要模型均已连接。';
    } on ProcessingFailure catch (e) {
      _message = e.message;
    } catch (_) {
      _message = '连接未完成，请检查网络和模型权限。';
    } finally {
      _probe = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool delete = false}) async {
    if (_busy || (!delete && !_form.currentState!.validate())) return;
    if (store.running) {
      toast(context, '请先等待当前会议处理结束');
      return;
    }
    if (delete &&
        !await confirm(
          context,
          isBrowser ? '移除本页 API Key？' : '移除本机 API Key？',
          '同时关闭自动处理。不影响已保存的会议。若要撤销密钥，请前往百炼控制台删除。',
          '移除',
        )) {
      return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await store.setKey(
        delete ? '' : _value,
        delete ? '' : _space.text.trim(),
      );
      if (!mounted) return;
      toast(
        context,
        delete
            ? '已移除密钥'
            : isBrowser
            ? '百炼配置仅本页有效'
            : '百炼配置已保存',
      );
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) toast(context, '无法更新安全存储，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsGuard(
    changed: _key.text.isNotEmpty || _space.text != store.workspace,
    saving: _busy && _probe == null,
    child: _screen(context),
  );

  Widget _screen(BuildContext context) {
    final color = _accent(context);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('阿里云百炼')),
      body: SafeArea(
        top: false,
        child: Form(
          key: _form,
          child: ListView(
            padding: _insets,
            children: [
              _panel(context, [
                Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.key_rounded, color: color),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _saved
                                  ? (isBrowser ? '当前页面已配置密钥' : '已保存本机密钥')
                                  : '连接你的百炼账号',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _saved
                            ? '当前密钥不会回显。留空继续使用，粘贴新密钥可直接替换。'
                            : '使用北京地域的同一把 API Key 转写和生成纪要。录音和导入无需配置。',
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          height: 1.55,
                        ),
                      ),
                      const SizedBox(height: 18),
                      TextFormField(
                        controller: _key,
                        autocorrect: false,
                        enableIMEPersonalizedLearning: false,
                        enableSuggestions: false,
                        readOnly: _busy,
                        obscureText: _hidden,
                        onChanged: _reset,
                        keyboardType: TextInputType.visiblePassword,
                        decoration: InputDecoration(
                          labelText: 'API Key',
                          hintText: _saved ? '保留当前密钥' : 'sk-…',
                          errorMaxLines: 3,
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: _hidden ? '显示输入' : '隐藏输入',
                            onPressed: () => setState(() => _hidden = !_hidden),
                            icon: Icon(
                              _hidden
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                        validator: (_) =>
                            RegExp(r'^[!-~]{1,512}$').hasMatch(_value)
                            ? null
                            : '请输入有效的 API Key，不含空格或换行',
                      ),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: const EdgeInsets.only(
                          top: 5,
                          bottom: 12,
                        ),
                        initiallyExpanded: store.workspace.isNotEmpty,
                        maintainState: true,
                        shape: const Border(),
                        title: const Text(
                          '业务空间 ID（可选）',
                          style: TextStyle(fontSize: 14),
                        ),
                        children: [
                          TextFormField(
                            controller: _space,
                            autocorrect: false,
                            enableSuggestions: false,
                            readOnly: _busy,
                            onChanged: _reset,
                            decoration: const InputDecoration(
                              labelText: '北京地域',
                              hintText: 'llm-…',
                              border: OutlineInputBorder(),
                              errorMaxLines: 3,
                            ),
                            validator: (s) =>
                                (s ?? '').trim().isEmpty ||
                                    RegExp(r'^llm-[a-z0-9-]{1,59}$')
                                        .hasMatch(s!.trim())
                                ? null
                                : '请输入以 llm- 开头的业务空间 ID',
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            '默认使用北京公共域名。如果账号需要专属域名，请填写创建密钥时所属的业务空间 ID。',
                          ),
                          TextButton(
                            onPressed: () =>
                                _open(context, '${_console}settings/workspace'),
                            child: const Text('查看业务空间'),
                          ),
                        ],
                      ),
                      if (_message.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              _message,
                              style: TextStyle(
                                color: _success ? color : scheme.error,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ),
                      if (_busy)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 14),
                          child: Column(
                            children: [
                              Text('正在验证或保存百炼配置…'),
                              SizedBox(height: 8),
                              LinearProgressIndicator(),
                            ],
                          ),
                        ),
                      Wrap(
                        spacing: 14,
                        runSpacing: 12,
                        children: [
                          FilledButton(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(56, 48),
                            ),
                            onPressed: _busy ? null : () => _save(),
                            child: const Text(isBrowser ? '仅本页使用' : '保存到本机'),
                          ),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(56, 48),
                            ),
                            onPressed: _busy ? null : _test,
                            child: const Text('测试连接'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        isBrowser
                            ? '密钥仅在本页内存中使用，刷新后须重新输入。部分百炼请求经同源 Cloudflare 函数转发。保存配置不调用模型，测试和处理可能产生费用。'
                            : '密钥保存在系统安全存储中。测试和处理可能产生费用，保存配置不会发起调用。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.6,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
              _section(context, '第一次使用'),
              _panel(context, [
                Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (step, title, body) in const [
                        ('1', '进入百炼控制台', '登录阿里云，选择华北 2（北京）地域并开通百炼服务。'),
                        (
                          '2',
                          '确认服务和费用',
                          '在「模型与费用」中选择转写和纪要模型，确认业务空间已获授权，并设置费用预警。',
                        ),
                        (
                          '3',
                          '创建并粘贴 API Key',
                          '在密钥管理页创建专用密钥，选择同一业务空间。复制到上方输入框，测试后保存。请勿使用阿里云账号密码或 AccessKey Secret。',
                        ),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                radius: 13,
                                backgroundColor: color.withValues(alpha: 0.12),
                                child: Text(
                                  step,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: color,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      title,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        height: 1.6,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      body,
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: scheme.onSurfaceVariant,
                                        height: 1.6,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.open_in_new, size: 18),
                        label: const Text('打开北京地域密钥管理'),
                        onPressed: () =>
                            _open(context, '${_console}model/settings/api-key'),
                      ),
                      TextButton(
                        onPressed: () => _open(context, '${_docs}get-api-key'),
                        child: const Text('查看官方图文教程'),
                      ),
                    ],
                  ),
                ),
              ]),
              if (_saved)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: TextButton(
                    onPressed: _busy ? null : () => _save(delete: true),
                    style: TextButton.styleFrom(foregroundColor: scheme.error),
                    child: const Text(
                      isBrowser ? '移除本页 API Key' : '移除本机 API Key',
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoPage extends StatelessWidget {
  const _InfoPage({required this.privacy});
  final bool privacy;
  static final _privacy = [
    (
      '录音和授权',
      '在开始录音、导入或云端处理之前，请告知所有参会人使用目的、处理范围、存储方式和第三方服务，并取得必要授权。请遵守所在组织和当地的相关要求。',
    ),
    (
      '本机数据保护',
      isBrowser
          ? '会议文字、进度与纪要提示词加密保存在当前站点，录音默认加密。密钥由当前浏览器保管，无法防止同源恶意脚本。清理站点数据将删除本地资料，请定期创建加密备份。API Key 仅在页面内存中使用。部分百炼请求由同源 Cloudflare 函数转发。'
          : '录音默认加密。关闭「本机录音加密」后，新录音和导入的音频以明文保存在应用私有目录，能访问该目录的人可读取音频。已有录音的保护方式不会变。会议文字、进度与纪要提示词仍加密，API Key 单独保存在系统安全存储中。备份始终用密码加密，恢复的录音也会加密。',
    ),
    if (supportsOfflineModels)
      (
        '离线模型与本机转写',
        '首次下载模型会连接 Cloudflare R2（file.voiceminutes.icxl.net），失败时自动切换至 GitHub。下载服务可见 IP 地址、请求时间和文件路径。下载请求不含录音、会议内容或密钥。离线转写在本机完成，生成纪要需另行确认发送文字。下载模型不会关闭自动云端处理。',
      ),
    (
      '云端处理及费用',
      '选择在线转写后，录音发送至阿里云百炼北京地域。逐字稿和纪要由你指定的文字服务处理，默认使用百炼，也可选择 DeepSeek 或其他兼容服务。自由 Markdown 会发送系统提示词、逐字稿、发言人显示名和时间。对话修订将发送当前纪要、指令和必要的上下文。文件转写使用百炼临时存储，录音链接有效期 48 小时，结果链接有效期 24 小时。声音和文字中可能包含姓名及其他敏感信息。请了解每个服务的使用条款与数据留存政策。开启自动处理后，新会议无需逐次确认，请按需关闭。',
    ),
    ('云端发言人区分', '同一场会议使用一次云端转写，百炼为发言人分配匿名编号。声笺不保存声纹，不跨会议识别身份。旧版已保存的声纹会在升级时清除。'),
    (
      '删除、备份与导出',
      '可在会议详情删除本机录音和记录。卸载前请创建加密备份。导出文档、字幕和分享缓存是明文，已分享的副本、加密备份和云端记录不会随本地删除而清除。',
    ),
    (
      '版本与模型检查',
      '检查更新或打开网页版客户端下载时，会向 GitHub 查询最新正式版，不发送密钥或会议数据。Android 默认在启动时检查，可在设置中关闭。查看模型列表时仅向百炼北京地域发送查询请求和认证信息。',
    ),
    ('密钥管理', '建议为本应用单独创建密钥并设置用量预警。手机遗失或密钥泄露时，请立刻到对应服务商撤销并创建新密钥。'),
  ];
  static const _help = [
    (
      '录音能在锁屏后继续吗？',
      isBrowser ? '请保持页面打开并避免休眠。锁屏、切换标签或浏览器回收页面都可能中断录音。重新打开后可恢复已写入的分块。' : '在应用前台开始录音并允许麦克风和通知权限后，可以锁屏或切换应用。来电、麦克风被占用、系统省电或强制停止可能中断录音。长会前请检查电量和空间。',
    ),
    (
      '短录音或没说话时怎么办？',
      '不足 1 分钟会询问是否保存、在本机存档或放弃。未检测到明显人声时不会自动转写。可在会议库中回听并决定是否手动提交。',
    ),
    (
      '怎样生成自由 Markdown？',
      '在「纪要设置」修改默认模式和系统提示词，也可以在处理前单独选择模式。两种纪要各自保存并共享逐字稿，切换查看不会调用模型。请勿在提示词中填写密钥。',
    ),
    ('怎么修改和导出纪要？', '在纪要页点铅笔编辑或删除条目，也可添加条目。对话修订先预览改动，确认后应用。导出前可勾选内容，不影响原会议。'),
    ('如何上传已有录音？', '选择上传录音，或从其他应用分享音频到声笺。应用会将音频导入本机。未开启自动处理时，确认转写后才会上传录音。'),
    (
      '为什么导入录音需要时间？',
      isBrowser ? '浏览器分块解码、转换采样率并保存原件。请留出足够空间，并保持页面打开。' : '手机要解码音频、转换采样率和声道，再分块保存。长录音和高采样率的立体声文件处理量更大。关闭加密仅省去音频加密步骤。Android 可在通知栏查看进度，iOS 导入时请保持前台。',
    ),
    (
      '导入成功后为什么还要上传？',
      '导入只在本机处理。确认云端转写后，文件转写模型才需要临时上传。存储服务拒绝时请查看提示中的状态码。上传未成功时不会提交转写任务。',
    ),
    (
      isBrowser ? '长录音上传使用什么格式？' : '长录音上传时如何选 AAC 或 WAV？',
      isBrowser
          ? '文件转写不足 5 分钟采用 WAV，5 至 120 分钟使用 MP3，约 22 MB/小时。查询已有任务无需重新上传。'
          : 'Android 上 5 至 120 分钟的文件转写默认先压缩为 AAC，每小时约 22 MB。直接上传 WAV 可省去压缩，每小时约 115.2 MB，网络慢时可能更久。可在「长录音压缩上传」调整默认方式，也可在手动确认时单独选择。查询已提交的任务无需重新上传。两种方式都不改变本机录音或加密设置。',
    ),
    (
      '如何连接模型？',
      '转写使用北京地域的百炼 API Key。在「模型与费用」选择百炼模型，或进入「纪要服务与思考强度」配置 DeepSeek 官方或自定义 HTTPS 服务。认证失败请核对密钥、地域、业务空间、模型权限和账户余额。',
    ),
    (
      '处理意外中断怎么办？',
      'Android 支持后台导入和处理。iOS 26 起，转写和生成纪要时可按提示切到后台，在锁屏或灵动岛查看进度。旧版或系统限制时只有短暂后台时间。请勿强制退出。导入中断请重新选择文件，云处理可从会议详情继续，超时请求可能重复计费。',
    ),
    (
      '哪些模型能区分发言人？',
      '默认使用 qwen-audio-3.1-asr-flash-filetrans，整场录音最长 2 小时，单次提交并由模型统一编号。Understanding 支持 10 分钟，ASR Flash 支持 5 分钟。超过短模型时长会提示改用文件转写，不会自动切段。',
    ),
    (
      '如何核对发言人和纪要？',
      '点击时间戳回听原音，在会议详情调整发言人、逐字稿和纪要。多人重叠、方言和远距离录音都会影响识别。金额、日期和任务负责人请再核对。',
    ),
    (
      '如何换手机？',
      '在旧设备创建加密备份，安全传输到新设备，在设置中选择恢复。备份不含 API Key，需单独配置。请妥善保存密码，声笺无法代为找回。',
    ),
  ];
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(privacy ? '隐私与数据' : '使用帮助')),
    body: SafeArea(
      top: false,
      child: ListView(
        padding: _insets,
        children: [
          for (final (title, text) in privacy ? _privacy : _help) ...[
            _section(context, title),
            _panel(context, [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  text,
                  style: const TextStyle(fontSize: 15, height: 1.7),
                ),
              ),
            ]),
          ],
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: () => _open(
              context,
              privacy ? '${_docs}data-security' : '${_docs}get-api-key',
            ),
            icon: const Icon(Icons.open_in_new, size: 18),
            label: Text(privacy ? '百炼合规资质与隐私说明' : '百炼 API Key 获取指南'),
          ),
        ],
      ),
    ),
  );
}
