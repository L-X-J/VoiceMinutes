import 'package:material_ui/material_ui.dart';

import 'ai/bailian.dart';
import 'ai/catalog.dart';
import 'store.dart';

Widget _speakerMode(BuildContext context, String id, {bool explain = false}) {
  final colors = Theme.of(context).colorScheme;
  final recommended = id == ModelCatalog.defaultAsr;
  final minutes = ModelCatalog.maxAudioMinutes(id);
  final limit = minutes >= 60 && minutes % 60 == 0
      ? '${minutes ~/ 60} 小时'
      : '$minutes 分钟';
  final file = id == ModelCatalog.filetransAsr;
  final method = file
      ? '文件转写'
      : id == ModelCatalog.understandingAsr
      ? 'SDR 模式'
      : '短音频转写';
  final summary = '$method · 整段最长 $limit';
  final handling = file
      ? '使用同一把百炼 API Key 上传单声道录音，临时文件链接有效期为 48 小时。'
      : '同一把百炼 API Key 可直接提交短音频。超出时长请改选文件转写。';
  return Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: recommended
                ? colors.primary
                : colors.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            child: Text(
              recommended ? '推荐 · 原生区分发言人' : '原生区分发言人',
              style: TextStyle(
                color: recommended ? colors.onPrimary : colors.onSurfaceVariant,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            explain
                ? '$summary。$handling'
                      '录音整段提交一次，不会切分。百炼返回匿名发言人和发言时间，编号仅用于本次会议。声笺不记忆声音。'
                : summary,
            style: TextStyle(
              color: colors.onSurfaceVariant,
              fontSize: 12,
              height: 1.55,
            ),
          ),
        ),
      ],
    ),
  );
}

String _money(double value) {
  if (value > 0 && value < .000001) return '< ¥0.000001';
  final amount = value
      .toStringAsFixed(6)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
  return '¥$amount';
}

String _minute(String id) {
  final value = ModelCatalog.perMinute(id);
  return value == null || value <= 0 ? '暂无每分钟估价' : '约 ${_money(value)} / 分钟';
}

class ModelSettingsPage extends StatefulWidget {
  const ModelSettingsPage({super.key, this.loadCatalog = ModelCatalog.fetch});

  final Future<ModelCatalog> Function(String key, String workspace) loadCatalog;

  @override
  State<ModelSettingsPage> createState() => _ModelSettingsPageState();
}

class _ModelSettingsPageState extends State<ModelSettingsPage> {
  final _builtIn = ModelCatalog.offline();
  final _overview = ScrollController();
  ModelCatalog? _remote;
  String? _error;
  String _asr = store.asrModel;
  String _text = store.textModel;
  bool _loading = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (store.key.isNotEmpty) _refresh();
  }

  @override
  void dispose() {
    _overview.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_loading || _saving || store.key.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _remote = await widget.loadCatalog(store.key, store.workspace);
    } on ProcessingFailure catch (e) {
      _error = e.message;
    } catch (_) {
      _error = '无法获取模型列表，请检查网络后重试。';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _connect() async {
    await Navigator.of(context).pushNamed('/key');
    if (mounted && store.key.isNotEmpty) await _refresh();
  }

  Future<void> _save() async {
    if (_saving || _loading) return;
    if (store.running || store.busy) {
      toast(context, '请等待当前任务结束再更换模型');
      return;
    }
    setState(() => _saving = true);
    try {
      await store.setModels(_asr, _text);
      if (!mounted) return;
      toast(context, '已保存模型选择');
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        toast(context, '未能保存模型选择，请稍后重试');
      }
    }
  }

  String get _status {
    if (_loading) return '正在从百炼获取兼容模型…';
    if (store.key.isEmpty) return '正在显示内置清单。配置 API Key 后可获取百炼模型列表。';
    final remote = _remote;
    if (_error != null) {
      final source = remote == null ? '内置清单' : '上次获取的列表';
      return '$_error\n当前显示$source，实际可用性请用「测试连接」确认。';
    }
    if (remote == null) return '当前显示内置清单';
    final speech = remote.asr.isEmpty
        ? '未返回兼容的转写模型'
        : '${remote.asr.length} 个转写模型';
    final language = remote.text.isEmpty
        ? '未返回兼容的文本模型'
        : '${remote.text.length} 个文本模型';
    return '百炼北京 · $speech，$language。具体权限请用「测试连接」确认。';
  }

  Widget _picker({required bool speech}) {
    final colors = Theme.of(context).colorScheme;
    final title = speech ? '语音转写（ASR）' : '纪要推理（文本）';
    final selected = speech ? _asr : _text;
    final fetched = speech ? _remote?.asr : _remote?.text;
    final fallback = fetched == null || fetched.isEmpty;
    final source = fallback ? (speech ? _builtIn.asr : _builtIn.text) : fetched;
    // File transcription may be absent from the synchronous model list.
    // Keep all built-in speech options reachable, marking unlisted ones.
    final unlisted = <String>{
      if (speech && !fallback)
        ..._builtIn.asr.where((id) => !source.contains(id)),
    };
    final ids = speech
        ? <String>{ModelCatalog.defaultAsr, ...source, ...unlisted}.toList()
        : source;
    final note = fetched == null
        ? null
        : fetched.isEmpty
        ? '该类使用内置清单，需确认可用性'
        : !fetched.contains(selected)
        ? '当前模型未出现在百炼返回的列表中'
        : null;
    return ListTile(
      enabled: !_loading && !_saving,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      title: Row(
        children: [
          Icon(
            speech ? Icons.graphic_eq_rounded : Icons.auto_awesome_outlined,
            color: colors.primary,
            size: 19,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
          ),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 6),
          Text(
            selected,
            style: TextStyle(
              color: colors.onSurface,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (speech) _speakerMode(context, selected, explain: true),
          const SizedBox(height: 4),
          Text(
            _minute(selected),
            style: TextStyle(color: colors.primary, fontSize: 13),
          ),
          Text(
            ModelCatalog.price(selected),
            style: const TextStyle(fontSize: 12, height: 1.6),
          ),
          if (note != null)
            Text(note, style: TextStyle(color: colors.error, fontSize: 12)),
        ],
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () async {
        final id = await Navigator.push<String>(
          context,
          MaterialPageRoute(
            builder: (_) => _PickerPage(
              title: title,
              ids: ids,
              selected: selected,
              builtIn: fallback,
              unlisted: unlisted,
            ),
          ),
        );
        if (id == null || !mounted) return;
        setState(() {
          if (speech) {
            _asr = id;
          } else {
            _text = id;
          }
        });
        // Bring the revised estimate into view before the user saves it.
        if (_overview.hasClients) _overview.jumpTo(0);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final estimate = ModelCatalog.combinedPerMinute(_asr, _text);
    final cost = estimate != null && estimate > 0 ? estimate : null;
    final hasKey = store.key.isNotEmpty;
    final exampleMinutes = ModelCatalog.maxAudioMinutes(_asr).clamp(1, 30);
    return Scaffold(
      appBar: AppBar(
        title: const Text('模型与费用'),
        actions: [
          if (hasKey)
            IconButton(
              tooltip: '刷新模型列表',
              onPressed: _loading || _saving ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          controller: _overview,
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: Color.alphaBlend(
                  colors.primary.withValues(alpha: .09),
                  colors.surface,
                ),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '每分钟录音 · 转写与纪要合计',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      cost == null ? '暂无合计估价' : '约 ${_money(cost)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 28,
                        color: colors.primary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      cost == null
                          ? '部分模型缺少可核实的报价，请在百炼控制台确认。'
                          : '按 $exampleMinutes 分钟会议估算约 ${_money(cost * exampleMinutes)}',
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 14, 4, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: LinearProgressIndicator(),
                    ),
                  Text(
                    _status,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: _error != null
                          ? colors.error
                          : colors.onSurfaceVariant,
                    ),
                  ),
                  if (!hasKey)
                    TextButton.icon(
                      onPressed: _saving ? null : _connect,
                      icon: const Icon(Icons.key_rounded),
                      label: const Text('配置 API Key'),
                    ),
                ],
              ),
            ),
            Material(
              color: colors.surface,
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  _picker(speech: true),
                  const Divider(indent: 16, endIndent: 16),
                  _picker(speech: false),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
              child: Text(
                ModelCatalog.pricingNote,
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.6,
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(18, 8, 18, 12),
        child: FilledButton(
          onPressed: _saving || _loading ? null : _save,
          child: Text(_saving ? '正在保存…' : '保存模型选择'),
        ),
      ),
    );
  }
}

class _PickerPage extends StatefulWidget {
  const _PickerPage({
    required this.title,
    required this.ids,
    required this.selected,
    required this.builtIn,
    required this.unlisted,
  });
  final String title, selected;
  final List<String> ids;
  final bool builtIn;
  final Set<String> unlisted;
  @override
  State<_PickerPage> createState() => _PickerPageState();
}

class _PickerPageState extends State<_PickerPage> {
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final list = widget.ids
        .where((id) => id.toLowerCase().contains(_query))
        .toList();
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: TextField(
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: widget.builtIn ? '搜索内置模型' : '搜索百炼模型',
                  prefixIcon: const Icon(Icons.search_rounded),
                ),
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              ),
            ),
            Expanded(
              child: list.isEmpty
                  ? const Center(child: Text('没有匹配的模型'))
                  : ListView.separated(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (ctx, index) {
                        final id = list[index];
                        final selected = id == widget.selected;
                        return Material(
                          color: selected
                              ? colors.primaryContainer
                              : colors.surface,
                          borderRadius: BorderRadius.circular(16),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 5,
                            ),
                            selected: selected,
                            title: Text(
                              id,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (ModelCatalog.isAsr(id))
                                  _speakerMode(context, id),
                                if (widget.unlisted.contains(id))
                                  Text(
                                    '内置 · 百炼未列出，请先确认权限',
                                    style: TextStyle(
                                      color: colors.error,
                                      fontSize: 12,
                                    ),
                                  ),
                                Text(
                                  '${_minute(id)}\n${ModelCatalog.price(id)}',
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                    fontSize: 13,
                                    height: 1.6,
                                  ),
                                ),
                              ],
                            ),
                            trailing: Icon(
                              selected
                                  ? Icons.check_circle_rounded
                                  : Icons.circle_outlined,
                              color: selected ? colors.primary : colors.outline,
                            ),
                            onTap: () => Navigator.pop(context, id),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
