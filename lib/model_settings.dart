import 'package:material_ui/material_ui.dart';

import 'ai/bailian.dart';
import 'ai/catalog.dart';
import 'models.dart';
import 'store.dart';
import 'text_service.dart';
import 'ui/settings_guard.dart';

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
      ? '单声道音频上传至百炼，临时文件链接有效期为 48 小时。'
            'Android 上满 5 分钟可选压缩为 AAC 节省流量，或直接上传 WAV。'
      : '短音频直接提交给百炼。超出时长可单次改用文件转写。';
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

typedef TextModelProbe = Future<void> Function(
  String key,
  String workspace,
  String model,
);

class ModelSettingsPage extends StatefulWidget {
  const ModelSettingsPage({
    super.key,
    this.loadCatalog = ModelCatalog.fetch,
    this.probeText,
  });

  final Future<ModelCatalog> Function(String key, String workspace) loadCatalog;
  final TextModelProbe? probeText;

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
  VerifiedTextService _selection = (
    endpoint: store.textEndpoint,
    secret: store.textKey,
  );
  bool get _external => _selection.endpoint.provider != TextProvider.bailian;

  Future<void> _service() async {
    final next = await Navigator.push<VerifiedTextService>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            TextServicePage(current: _selection, bailianModel: _text),
      ),
    );
    if (!mounted || next == null) return;
    setState(() => _selection = next);
    toast(context, '请点「保存模型选择」应用新设置');
  }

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
      final models = await widget.loadCatalog(store.key, store.workspace);
      if (!mounted) return;
      final current = ModelCatalog(
        asr: models.asr.where(ModelCatalog.isAsr).toSet().toList(),
        text: models.text.where(ModelCatalog.isText).toSet().toList(),
      );
      _remote = current;
      // A manual refresh can remove an unsaved candidate. Do not silently
      // persist it, and never replace an already-saved model with a new one.
      final previous = (_asr, _text);
      if (!current.text.contains(_text) && _text != store.textModel) {
        _text = store.textModel;
        if (!_external) {
          _selection = (
            endpoint: store.externalText
                ? TextEndpoint(model: _text)
                : store.textEndpoint,
            secret: '',
          );
        }
      }
      if (_asr != ModelCatalog.filetransAsr && !current.asr.contains(_asr)) {
        _asr = store.asrModel;
      }
      if (previous != (_asr, _text)) {
        toast(context, '部分候选已不在列表中，已撤销相应的未保存选择。');
      }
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

  Future<void> _disconnect() async {
    if (!await confirm(
          context,
          '移除外部纪要服务？',
          '立即从本机移除该服务的密钥和地址，恢复百炼纪要设置。自动处理会暂停，已有会议不受影响。无需调用模型。',
          '移除并恢复',
        ) ||
        !mounted) {
      return;
    }
    setState(() => _saving = true);
    try {
      await store.setModels(store.asrModel, store.textModel);
      if (mounted) {
        toast(context, '已移除外部服务，自动处理已暂停');
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _saving = false);
        toast(context, '移除失败，请稍后重试');
      }
    }
  }

  Future<void> _save() async {
    if (_saving || _loading) return;
    if (store.running || store.busy) {
      toast(context, '请等待当前任务结束再更换模型');
      return;
    }
    setState(() => _saving = true);
    try {
      final wasAuto = store.auto;
      await store.setModels(
        _asr,
        _text,
        endpoint: _selection.endpoint,
        secret: _selection.secret,
      );
      if (!mounted) return;
      toast(
        context,
        wasAuto && !store.auto ? '已保存，自动处理已暂停，请核对后重新开启' : '已保存模型选择',
      );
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
      return '$_error\n当前显示$source。更换纪要模型前需验证短文本。';
    }
    if (remote == null) return '当前显示内置清单';
    final speech = remote.asr.isEmpty
        ? '未返回兼容的转写模型'
        : '${remote.asr.length} 个转写模型';
    final language = remote.text.isEmpty
        ? '未返回兼容的文本模型'
        : '${remote.text.length} 个文本模型';
    return '百炼北京 · $speech，$language。切换纪要模型前会请你确认短文本验证，可能计费。';
  }

  Widget _picker({required bool speech}) {
    final colors = Theme.of(context).colorScheme;
    final title = speech ? '语音转写（ASR）' : '纪要推理（文本）';
    final selected = speech ? _asr : _text;
    final fetched = speech ? _remote?.asr : _remote?.text;
    final source = fetched ?? (speech ? _builtIn.asr : _builtIn.text);
    // File transcription may be absent from the synchronous model list.
    // Only Filetrans can be offered as a clearly marked unlisted exception.
    final unlistedFile = speech && !source.contains(ModelCatalog.filetransAsr);
    final ids = speech
        ? <String>{ModelCatalog.filetransAsr, ...source}.toList()
        : source;
    final note = fetched == null
        ? null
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
          if (!speech && selected != store.textModel)
            Text(
              '短文本验证通过，保存后生效',
              style: TextStyle(color: colors.primary, fontSize: 12),
            ),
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
        final hadKey = store.key.isNotEmpty;
        final id = await Navigator.push<String>(
          context,
          MaterialPageRoute(
            builder: (_) => _PickerPage(
              title: title,
              ids: ids,
              selected: selected,
              builtIn: fetched == null,
              unlistedFile: unlistedFile,
              speech: speech,
              probeText: widget.probeText,
            ),
          ),
        );
        if (!mounted) return;
        if (!hadKey && store.key.isNotEmpty) {
          await _refresh();
          return;
        }
        if (id == null || id == selected) return;
        setState(() {
          if (speech) {
            _asr = id;
          } else {
            _text = id;
            _selection = (endpoint: TextEndpoint(model: id), secret: '');
          }
        });
        // Bring the revised estimate into view before the user saves it.
        if (_overview.hasClients) _overview.jumpTo(0);
      },
    );
  }

  @override
  Widget build(BuildContext context) => SettingsGuard(
    changed:
        _asr != store.asrModel ||
        _text != store.textModel ||
        _selection.endpoint.identity != store.textEndpoint.identity ||
        _selection.endpoint.inputPrice != store.textEndpoint.inputPrice ||
        _selection.endpoint.outputPrice != store.textEndpoint.outputPrice ||
        _selection.endpoint.currency != store.textEndpoint.currency ||
        _selection.secret != store.textKey,
    saving: _saving,
    child: _screen(context),
  );

  Widget _screen(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ep = _selection.endpoint;
    final estimate = _external
        ? null
        : ModelCatalog.combinedPerMinute(_asr, _text);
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
                          ? _external
                                ? '仅转写${_minute(_asr)}，文字由${ep.provider.label}另行计费。'
                                : '部分模型缺少可核实的报价，请在百炼控制台确认。'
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
                  if (!_external) _picker(speech: false),
                  if (!_external) const Divider(indent: 16, endIndent: 16),
                  ListTile(
                    title: const Text('纪要服务与思考强度'),
                    subtitle: Text(
                      _external
                          ? '${ep.label}\n${ep.uri!.authority} · 思考强度 ${ep.effortLabel}'
                                '${ep.inputPrice == null ? '' : '\n输入 ${ep.inputPrice} · 输出 ${ep.outputPrice} ${ep.currency}/百万 Token'}'
                          : '百炼 · ${ep.effortLabel}\n支持 DeepSeek 和自定义 OpenAI 兼容接口',
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _saving || _loading ? null : _service,
                  ),
                  if (store.externalText)
                    TextButton.icon(
                      icon: const Icon(Icons.link_off_rounded),
                      label: const Text('移除外部纪要服务'),
                      onPressed: _saving || _loading ? null : _disconnect,
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
              child: Text(
                '${ModelCatalog.pricingNote} 思考用量可能产生额外费用。更改模型或服务后需重新开启自动处理。',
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
          onPressed:
              _saving ||
                  _loading ||
                  (!hasKey && !_external && !store.externalText)
              ? null
              : _save,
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
    required this.unlistedFile,
    required this.speech,
    required this.probeText,
  });
  final String title, selected;
  final List<String> ids;
  final bool builtIn, unlistedFile, speech;
  final TextModelProbe? probeText;
  @override
  State<_PickerPage> createState() => _PickerPageState();
}

class _PickerPageState extends State<_PickerPage> {
  String _query = '';
  String? _testing;
  Bailian? _client;

  @override
  void dispose() {
    _client?.close();
    _client = null;
    super.dispose();
  }

  Future<void> _select(String id) async {
    if (_testing != null || ModalRoute.of(context)?.isCurrent != true) return;
    FocusScope.of(context).unfocus();
    if (id == widget.selected) {
      Navigator.pop(context);
      return;
    }
    final key = store.key;
    final workspace = store.workspace;
    if (key.isEmpty) {
      if (await confirm(
            context,
            '先配置百炼 API Key',
            '内置清单仅供预览。配置后会重新获取可用候选，不会自动发起推理或转写。',
            '去配置',
          ) &&
          mounted) {
        await Navigator.of(context).pushNamed('/key');
        if (mounted && store.key.isNotEmpty) Navigator.pop(context);
      }
      return;
    }
    if (widget.speech || id == store.textModel) {
      Navigator.pop(context, id);
      return;
    }
    if (store.running || store.busy) {
      toast(context, '请等待当前任务结束再验证模型');
      return;
    }
    if (!await confirm(
          context,
          '验证纪要模型？',
          '将使用已保存的百炼 API Key 向 $id 发送一条内置短文本，验证${store.defaultMinuteMode.label}输出，可能按用量计费。'
              '\n\n不会发送录音或会议内容，也不会发送自定义提示词。验证通过后，仍需保存模型选择。',
          '开始验证',
        ) ||
        !mounted) {
      return;
    }
    if (key != store.key || workspace != store.workspace) {
      toast(context, '百炼配置已更改，请返回刷新模型列表');
      return;
    }
    setState(() => _testing = id);
    String? error;
    try {
      final probe = widget.probeText;
      if (probe != null) {
        await probe(key, workspace, id);
      } else {
        final client = Bailian(key, workspace, textModel: id);
        _client = client;
        await client.probeText(
          markdown: store.defaultMinuteMode == MinuteMode.markdown,
        );
      }
    } on ProcessingFailure catch (e) {
      error = e.message.contains(key) ? '请检查百炼配置。' : e.message;
    } catch (_) {
      error = '请检查网络和模型权限，重试前请核对百炼用量。';
    } finally {
      _client?.close();
      _client = null;
    }
    // Back navigation cancels selection even if the provider replies while
    // this route is still mounted during its exit animation.
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) {
      setState(() => _testing = null);
      return;
    }
    if (key != store.key || workspace != store.workspace) {
      error = '百炼配置已更改，请返回刷新模型列表。';
    }
    if (error != null) {
      setState(() => _testing = null);
      toast(context, '验证未通过，未更换模型。$error');
      return;
    }
    Navigator.pop(context, id);
  }

  Widget _progress(String id) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 20),
          const Text('正在验证短文本输出格式…'),
          const SizedBox(height: 8),
          Text(id, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          const Text('返回会取消选择，已发出的请求仍可能计费。', textAlign: TextAlign.center),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: SafeArea(
      top: false,
      child: IndexedStack(
        index: _testing == null ? 0 : 1,
        children: [
          _choices(context),
          if (_testing case final id?) _progress(id),
        ],
      ),
    ),
  );

  Widget _choices(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final list = widget.ids
        .where((id) => id.toLowerCase().contains(_query))
        .toList();
    return Column(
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
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      widget.ids.isEmpty
                          ? '百炼未返回兼容的文本模型。请检查模型权限后返回刷新。'
                          : '没有匹配的模型',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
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
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (ModelCatalog.isAsr(id))
                              _speakerMode(context, id),
                            if (widget.unlistedFile &&
                                id == ModelCatalog.filetransAsr)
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
                        onTap: () => _select(id),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
