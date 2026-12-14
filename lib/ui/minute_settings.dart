part of '../settings.dart';

class _MinuteSettings extends StatefulWidget {
  const _MinuteSettings();

  @override
  State<_MinuteSettings> createState() => _MinuteSettingsState();
}

class _MinuteSettingsState extends State<_MinuteSettings> {
  MinuteMode _mode = store.defaultMinuteMode;
  final _prompt = TextEditingController(text: store.markdownPrompt);
  final _focus = FocusNode();
  bool _expanded = false;
  bool _saving = false;
  String? _error;

  bool get _changed =>
      _mode != store.defaultMinuteMode || _prompt.text != store.markdownPrompt;

  @override
  void dispose() {
    _focus.dispose();
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _reset() async {
    if (!await confirm(
          context,
          '恢复默认提示词？',
          '当前编辑框中的内容将被替换。保存修改后，新任务才会使用默认提示词。',
          '恢复默认',
        ) ||
        !mounted) {
      return;
    }
    setState(() {
      _prompt.text = defaultMarkdownPrompt;
      _error = null;
    });
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: _prompt.text));
      if (mounted) toast(context, '已复制提示词');
    } catch (_) {
      if (mounted) toast(context, '复制失败，请选中文字后手动复制');
    }
  }

  Future<void> _save() async {
    if (_saving || !_changed) return;
    if (_prompt.text.trim().isEmpty) {
      setState(() => _error = '系统提示词不能为空');
      _focus.requestFocus();
      return;
    }
    if (store.auto &&
        _mode == MinuteMode.markdown &&
        !await confirm(
          context,
          '自动处理将使用这份提示词',
          '新会议会将提示词、发言人显示名、时间和逐字稿发送至${store.textDestination}，请确认内容适合发送。',
          '确认保存',
        )) {
      return;
    }
    if (!mounted) return;
    setState(() => _saving = true);
    try {
      await store.setMinuteSettings(_mode, _prompt.text);
      if (mounted) toast(context, '纪要设置已保存');
    } catch (_) {
      if (mounted) toast(context, '未能保存纪要设置，编辑内容已保留，请稍后重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SettingsGuard(
      changed: _changed,
      saving: _saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_expanded ? '系统提示词' : '纪要设置'),
          actions: [
            IconButton(
              tooltip: '复制提示词',
              onPressed: _copy,
              icon: const Icon(Icons.copy_rounded),
            ),
            IconButton(
              tooltip: _expanded ? '收起编辑' : '展开编辑',
              onPressed: () {
                setState(() => _expanded = !_expanded);
                if (_expanded) _focus.requestFocus();
              },
              icon: Icon(
                _expanded
                    ? Icons.close_fullscreen_rounded
                    : Icons.open_in_full_rounded,
              ),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!_expanded) ...[
                    _section(context, '默认纪要模式'),
                    RadioGroup<MinuteMode>(
                      groupValue: _mode,
                      onChanged: (mode) {
                        if (mode != null && !_saving) {
                          setState(() => _mode = mode);
                        }
                      },
                      child: _panel(context, [
                        for (final mode in MinuteMode.values)
                          RadioListTile<MinuteMode>(
                            value: mode,
                            selected: mode == _mode,
                            enabled: !_saving,
                            title: Text(mode.label),
                            subtitle: Text(
                              mode == MinuteMode.markdown
                                  ? '按你的提示词自由组织内容和格式。'
                                  : '整理摘要、决议、待办和发言人观点，支持原文回听。',
                            ),
                          ),
                      ]),
                    ),
                  ],
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      Text(
                        'Markdown 系统提示词',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      TextButton.icon(
                        onPressed: _saving ? null : _reset,
                        icon: const Icon(Icons.restore_rounded, size: 18),
                        label: const Text('恢复默认提示词'),
                      ),
                    ],
                  ),
                  SizedBox(
                    height: _expanded
                        ? (constraints.maxHeight - 86).clamp(
                            180,
                            double.infinity,
                          )
                        : 230,
                    child: TextField(
                      controller: _prompt,
                      readOnly: _saving,
                      focusNode: _focus,
                      enableSuggestions: false,
                      autocorrect: false,
                      enableIMEPersonalizedLearning: false,
                      smartQuotesType: SmartQuotesType.disabled,
                      smartDashesType: SmartDashesType.disabled,
                      expands: true,
                      maxLines: null,
                      textAlignVertical: TextAlignVertical.top,
                      style: const TextStyle(height: 1.65),
                      onChanged: (_) => setState(() => _error = null),
                      decoration: InputDecoration(
                        hintText: '输入完整系统提示词',
                        filled: true,
                        fillColor: colors.surface,
                        errorText: _error,
                        counterText: '${_prompt.text.characters.length} 字符',
                      ),
                    ),
                  ),
                  if (!_expanded)
                    Text(
                      '保存后加密存储，随加密备份导出。自由 Markdown 会将提示词、发言人显示名、时间和逐字稿发给所选文字服务。请勿填写密钥。已有纪要不会被修改。',
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 13,
                        height: 1.6,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(18, 8, 18, 12),
          child: FilledButton(
            onPressed: _saving || !_changed ? null : _save,
            child: Text(_saving ? '正在保存…' : '保存修改'),
          ),
        ),
      ),
    );
  }
}
