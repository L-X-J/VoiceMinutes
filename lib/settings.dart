import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'ai/bailian.dart';
import 'pipeline.dart';
import 'store.dart';

const _version = '1.0.0';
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

Future<void> _open(BuildContext context, String url) async {
  try {
    if (await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) {
      return;
    }
  } catch (_) {
    /* Let the user copy the URL even without a browser. */
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('请用浏览器打开'),
      content: SelectableText(url),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

bool _registered = false;
void _registerLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    for (final (names, path) in const [
      (['VoiceMinutes'], 'LICENSE'),
      (['Noto Sans SC'], 'assets/fonts/OFL.txt'),
      (
        ['CAM++', 'ONNX Runtime', 'pyannote', 'sherpa-onnx'],
        'assets/models/NOTICE.md',
      ),
    ]) {
      yield LicenseEntryWithLineBreaks(
        names,
        await rootBundle.loadString(path),
      );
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

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _backingUp = false;

  @override
  void initState() {
    super.initState();
    _registerLicenses();
  }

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

  Future<void> _auto(bool enabled) async {
    if (enabled && store.key.isEmpty) {
      if (await confirm(
            context,
            '先连接阿里云百炼',
            '请先设置自己的 API Key，再开启自动处理。',
            '去设置',
          ) &&
          mounted) {
        await Navigator.of(context).pushNamed('/key');
      }
      return;
    }
    if (enabled &&
        !await confirm(
          context,
          '开启自动处理？',
          '录音结束或上传已有录音后，声笺将自动把语音片段和文字发送至阿里云百炼，费用从你的百炼账号结算。请确保每次处理前均已获得参会者授权。可随时在此关闭。',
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
          restore ? '恢复完成，新增 ${store.meetings.length - old} 场会议' : '加密备份已保存',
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
      return Scaffold(
        appBar: AppBar(title: const Text('设置')),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: _insets,
            children: [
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
                    style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text('VoiceMinutes   ·   v$_version'),
                ),
              ]),
              _section(context, '智能处理'),
              _panel(context, [
                _row(
                  Icons.key_rounded,
                  '阿里云百炼',
                  () => Navigator.of(context).pushNamed('/key'),
                  note: connected
                      ? '已保存 API Key   ·   北京地域'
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
                  Icons.auto_awesome_outlined,
                  '自动转写与生成纪要',
                  () => _auto(!store.auto),
                  note: '自动上传语音和文字，按用量计费',
                  end: Switch(
                    value: store.auto,
                    onChanged: _auto,
                    activeTrackColor: _accent(context),
                  ),
                ),
                _divider(),
                _row(
                  Icons.graphic_eq_rounded,
                  '声纹管理',
                  () => _show(context, const _VoicesPage()),
                  note: '已记住 ${store.profiles.length} 人   ·   仅在本机匹配',
                ),
              ]),
              _section(context, '本机数据'),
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
                  note: '保留本机数据，跳过重复会议',
                ),
                if (_backingUp) const LinearProgressIndicator(),
              ]),
              _section(context, '通用'),
              _panel(context, [
                _row(
                  Icons.brightness_6_outlined,
                  '外观',
                  _theme,
                  note: _themeNames[store.theme],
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
                _row(
                  Icons.description_outlined,
                  '使用许可与第三方声明',
                  () => showLicensePage(
                    context: context,
                    applicationName: '声笺',
                    applicationVersion: _version,
                    applicationIcon: Image.asset(
                      'assets/branding/icon-rounded.png',
                      cacheWidth: 120,
                      width: 40,
                    ),
                    applicationLegalese:
                        'VoiceMinutes · Sustainable Use License 1.0',
                  ),
                ),
              ]),
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 20, 6, 8),
                child: Text(
                  '支持个人和企业内部免费使用，禁止收费转售。百炼服务费由阿里云按实际用量结算。',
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
                    ? '选择备份后将导入会议和声纹。同名声纹保留本机版本。请只恢复可信的文件。'
                    : '备份包含录音、会议内容和已授权的声纹。请妥善保管密码，遗失后无法恢复。',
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
    if (_message.isNotEmpty) {
      setState(() {
        _message = '';
        _success = false;
      });
    }
  }

  Future<void> _test() async {
    if (_busy || !_form.currentState!.validate()) return;
    if (!await confirm(
          context,
          '测试两个模型？',
          '将向阿里云百炼发送内置短音频和测试文字，不会使用你的会议。语音识别与文本生成按实际调用计费。',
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
      final probe = Pipeline(key: _value, workspace: _space.text.trim());
      _probe = probe;
      await probe.test();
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
          '移除本机 API Key？',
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
      toast(context, delete ? '已移除本机密钥' : '百炼配置已保存');
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) toast(context, '无法更新安全存储，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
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
                              _saved ? '已保存本机密钥' : '连接你的百炼账号',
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
                          child: LinearProgressIndicator(),
                        ),
                      FilledButton(
                        onPressed: _busy ? null : () => _save(),
                        child: const Text('保存到本机'),
                      ),
                      OutlinedButton(
                        onPressed: _busy ? null : _test,
                        child: const Text('测试连接'),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '密钥保存在系统安全存储中。测试和处理可能产生费用，保存配置不会发起调用。',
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
                          '确认业务空间可用 qwen3-asr-flash 和 qwen-plus，建议设置费用预警。',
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
                    child: const Text('移除本机 API Key'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoicesPage extends StatefulWidget {
  const _VoicesPage();
  @override
  State<_VoicesPage> createState() => _VoicesPageState();
}

class _VoicesPageState extends State<_VoicesPage> {
  bool _saving = false;
  Future<void> _change(VoidCallback change, String message) async {
    if (!mounted || _saving) return;
    if (store.running || store.busy) {
      toast(context, '请先等待当前任务结束');
      return;
    }
    final before = Map.of(store.profiles);
    setState(() => _saving = true);
    try {
      change();
      await store.save();
      if (mounted) toast(context, message);
    } catch (_) {
      store.profiles
        ..clear()
        ..addAll(before);
      if (mounted) toast(context, '声纹更改未保存，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _rename(String old) async {
    final form = GlobalKey<FormState>();
    String next = old;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('更改声纹姓名'),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: old,
            autofocus: true,
            maxLength: 40,
            decoration: const InputDecoration(
              labelText: '姓名',
              helperText: '不修改历史会议中的姓名',
            ),
            onChanged: (s) => next = s.trim(),
            validator: (_) => next.isEmpty
                ? '请输入姓名'
                : old != next && store.profiles.containsKey(next)
                ? '已有同名声纹，请换个姓名'
                : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(ctx, next);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (name == null || name == old || !mounted) return;
    await _change(() {
      store.profiles[name] = store.profiles.remove(old)!;
    }, '已更改声纹姓名');
  }

  Future<void> _remove({String? name, int? sample}) async {
    final all = name == null;
    final label = all
        ? '全部声纹'
        : sample == null
        ? '“$name”的声纹'
        : '“$name”的样本 ${sample + 1}';
    if (!await confirm(
      context,
      '删除$label？',
      '删除后无法撤回。历史会议中的姓名、录音和已导出的备份仍会保留。',
      '删除',
    )) {
      return;
    }
    await _change(() {
      if (name == null) {
        store.profiles.clear();
      } else if (sample == null || store.profiles[name]!.length == 1) {
        store.profiles.remove(name);
      } else {
        store.profiles[name] = List.of(store.profiles[name]!)..removeAt(sample);
      }
    }, '已删除$label');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('声纹管理')),
    body: ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final names = store.profiles.keys.toList()..sort();
        final scheme = Theme.of(context).colorScheme;
        return SafeArea(
          top: false,
          child: ListView(
            padding: _insets,
            children: [
              const Text(
                '只有经本人单独同意的声纹才能保留。样本是本机匹配用的数字特征，不包含可播放的音频。改名或删除不会修改历史会议。',
                style: TextStyle(height: 1.65),
              ),
              if (names.isEmpty) ...[
                const SizedBox(height: 38),
                _panel(context, [
                  const SizedBox(height: 32),
                  Icon(
                    Icons.graphic_eq_rounded,
                    color: _accent(context),
                    size: 52,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '还没有记住的声音',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Padding(
                    padding: EdgeInsets.fromLTRB(22, 10, 22, 30),
                    child: Text(
                      '在会议详情中打开“发言人”，核对发言片段后即可登记声纹。',
                      textAlign: TextAlign.center,
                      style: TextStyle(height: 1.6),
                    ),
                  ),
                ]),
              ] else ...[
                _section(context, '本机已记住 ${names.length} 人'),
                for (final name in names)
                  Padding(
                    key: ValueKey(name),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _panel(context, [
                      ExpansionTile(
                        shape: const Border(),
                        leading: CircleAvatar(
                          backgroundColor: _accent(context)
                              .withValues(alpha: 0.12),
                          child: Icon(
                            Icons.person_outline,
                            color: _accent(context),
                          ),
                        ),
                        title: Text(name),
                        subtitle: Text('${store.profiles[name]!.length} 个样本'),
                        children: [
                          for (var i = 0; i < store.profiles[name]!.length; i++)
                            ListTile(
                              dense: true,
                              title: Text('样本 ${i + 1}'),
                              leading: const Icon(Icons.graphic_eq_rounded),
                              trailing: IconButton(
                                tooltip: '删除样本 ${i + 1}',
                                onPressed: _saving
                                    ? null
                                    : () => _remove(name: name, sample: i),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                ),
                              ),
                            ),
                          const Divider(height: 1),
                          Wrap(
                            spacing: 12,
                            children: [
                              TextButton(
                                onPressed: _saving ? null : () => _rename(name),
                                child: const Text('更改姓名'),
                              ),
                              TextButton(
                                onPressed: _saving
                                    ? null
                                    : () => _remove(name: name),
                                style: TextButton.styleFrom(
                                  foregroundColor: scheme.error,
                                ),
                                child: const Text('忘记此人'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ]),
                  ),
                TextButton(
                  onPressed: _saving ? null : () => _remove(),
                  style: TextButton.styleFrom(foregroundColor: scheme.error),
                  child: const Text('清空全部声纹'),
                ),
              ],
            ],
          ),
        );
      },
    ),
  );
}

class _InfoPage extends StatelessWidget {
  const _InfoPage({required this.privacy});
  final bool privacy;
  static const _privacy = [
    (
      '录音和授权',
      '在开始录音、导入或云端处理之前，请告知所有参会人使用目的、处理范围、存储方式和第三方服务，并取得必要授权。请遵守所在组织和当地的相关要求。',
    ),
    (
      '仅在设备保存的内容',
      '声笺无需注册。会议、语音、任务进度和声纹以加密形式存储在本机。API Key 单独保存在系统安全存储中。受控、越狱或已获取 root 权限的设备仍有泄露风险。',
    ),
    (
      '云端处理及费用',
      '开启转写后，录音片段和文字会直接发送至阿里云百炼北京地域。声音和文字中可能包含姓名及其他敏感信息。云端数据使用与留存遵循阿里云的服务条款。开启自动处理后，新会议无需逐次确认，请按需关闭。',
    ),
    (
      '声纹属于敏感个人信息',
      '跨会议识别需要获得本人单独同意。声纹特征仅用于本机匹配，模型可能误认，请核对重要发言。可在声纹管理中删除样本或撤回授权。声纹不能用于身份认证。',
    ),
    (
      '删除、备份与导出',
      '在会议详情删除本地录音和记录，另在声纹管理中删除已登记样本。卸载前请创建加密备份。导出文档、字幕和分享缓存是明文，已分享的副本、加密备份和云端记录不会随本地删除而清除。',
    ),
    ('密钥管理', '建议为本应用单独创建密钥并设置用量预警。手机遗失或密钥泄露时，请立刻在百炼控制台撤销并创建新密钥。'),
  ];
  static const _help = [
    (
      '录音能在锁屏后继续吗？',
      '在应用前台开始录音并允许麦克风和通知权限后，可以锁屏或切换应用。来电、麦克风被占用、系统省电或强制停止可能中断录音。长会前请检查电量和空间。',
    ),
    ('如何上传已有录音？', '选择上传录音，或从其他应用分享音频到声笺。应用会将音频导入本机。未开启自动处理时，确认转写后才会上传语音片段。'),
    (
      '如何连接模型？',
      '使用北京地域的百炼 API Key。默认调用 qwen3-asr-flash 语音识别和 qwen-plus 文本模型。认证失败请核对密钥、地域、业务空间、模型权限和账户余额。',
    ),
    ('处理意外中断怎么办？', '处理长录音时建议接通电源并保持应用在前台。失败后可在会议详情继续已保存的步骤，超时未确认的请求可能重复计费。'),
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
