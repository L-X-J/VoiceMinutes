import 'package:material_ui/material_ui.dart';

import 'platforms/bridge.dart' show isBrowser;

import 'ai/bailian.dart';
import 'models.dart';
import 'store.dart';
import 'ui/settings_guard.dart';

typedef VerifiedTextService = ({TextEndpoint endpoint, String secret});

/// A verified but unsaved choice. The parent writes it with the ASR model in
/// one operation. Never populate a form with a previously saved credential.
class TextServicePage extends StatefulWidget {
  const TextServicePage({
    super.key,
    required this.current,
    required this.bailianModel,
    this.verify,
  });

  final VerifiedTextService current;
  final String bailianModel;
  final Future<void> Function(VerifiedTextService)? verify;

  @override
  State<TextServicePage> createState() => _TextServicePageState();
}

class _TextServicePageState extends State<TextServicePage> {
  late final initial = widget.current.endpoint;
  late TextProvider provider = initial.provider;
  late ThinkingEffort effort = initial.effort;
  late String deepseek = initial.provider == TextProvider.deepseek
      ? initial.model
      : TextEndpoint.deepseekModels.first;
  late final url = TextEditingController(text: initial.baseUrl);
  late final model = TextEditingController(
    text: initial.provider == TextProvider.custom ? initial.model : '',
  );
  late bool strict = initial.strictSchema;
  final key = TextEditingController();
  late final input = TextEditingController(
    text: initial.inputPrice?.toString() ?? '',
  );
  late final output = TextEditingController(
    text: initial.outputPrice?.toString() ?? '',
  );
  late final currency = TextEditingController(text: initial.currency);

  double? _rate(TextEditingController field) {
    if (provider != TextProvider.custom || field.text.trim().isEmpty) {
      return null;
    }
    return double.tryParse(field.text.trim()) ?? double.nan;
  }

  bool get _priceChanged =>
      provider == TextProvider.custom &&
      (_rate(input) != initial.inputPrice ||
          _rate(output) != initial.outputPrice ||
          currency.text.trim().toUpperCase() != initial.currency);

  bool get _priceOnly =>
      _priceChanged &&
      reusable &&
      key.text.isEmpty &&
      next.identity == initial.identity;
  bool checking = false;
  String? problem;
  Bailian? client;

  String get modelId => switch (provider) {
    TextProvider.bailian => widget.bailianModel,
    TextProvider.deepseek => deepseek,
    TextProvider.custom => model.text.trim(),
  };

  TextEndpoint get next => TextEndpoint(
    provider: provider,
    model: modelId,
    effort: effort,
    baseUrl: provider == TextProvider.custom ? url.text.trim() : '',
    strictSchema: provider == TextProvider.custom && strict,
    inputPrice: _rate(input),
    outputPrice: _rate(output),
    currency: provider == TextProvider.custom
        ? currency.text.trim().toUpperCase()
        : 'CNY',
  );

  bool get reusable {
    if (initial.provider != provider || widget.current.secret.isEmpty) {
      return false;
    }
    try {
      return next.uri == initial.uri;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    client?.close();
    for (final field in [url, model, key, input, output, currency]) {
      field.dispose();
    }
    super.dispose();
  }

  void _provider(TextProvider value) {
    if (provider == value || checking) return;
    setState(() {
      key.clear();
      problem = null;
      provider = value;
      effort = ThinkingEffort.auto;
    });
  }

  Future<void> _check() async {
    if (checking) return;
    FocusScope.of(context).unfocus();
    final ep = next;
    final local = provider == TextProvider.bailian;
    try {
      ep.validate();
      if ((ep.inputPrice == null) != (ep.outputPrice == null)) {
        throw const ProcessingFailure('请同时填写输入和输出单价，或同时留空。');
      }
    } on ProcessingFailure catch (e) {
      setState(() => problem = e.message);
      return;
    }
    final secret = local
        ? ''
        : key.text.trim().isNotEmpty
        ? key.text.trim()
        : reusable
        ? widget.current.secret
        : '';
    if (local && store.key.isEmpty) {
      if (initial.provider != TextProvider.bailian &&
          effort == ThinkingEffort.auto) {
        Navigator.pop<VerifiedTextService>(context, (endpoint: ep, secret: ''));
      } else {
        setState(() => problem = '请先在阿里云百炼设置中填写 Key。');
      }
      return;
    }
    if (!local && (secret.isEmpty || secret == store.key)) {
      setState(() => problem = '请填写该服务专用的 API Key，不要使用百炼密钥。');
      return;
    }
    // A local price edit never requires another paid model probe.
    if (_priceOnly) {
      Navigator.pop<VerifiedTextService>(context, (
        endpoint: ep,
        secret: secret,
      ));
      return;
    }
    final address = ep.uri?.toString() ?? '北京地域百炼';
    if (!await confirm(
          context,
          '验证纪要服务？',
          '${ep.label}\n思考强度 · ${ep.effortLabel}\n$address\n\n向上述服务发送固定短句，检查${store.defaultMinuteMode.label}输出，可能计费。不会发送会议、录音或自定义提示词。请确认服务地址可信。',
          '开始验证',
        ) ||
        !mounted) {
      return;
    }
    final selection = (endpoint: ep, secret: secret);
    setState(() {
      checking = true;
      problem = null;
    });
    try {
      if (widget.verify != null) {
        await widget.verify!(selection);
      } else {
        client = Bailian(
          local ? store.key : '',
          local ? store.workspace : '',
          textEndpoint: ep,
          textKey: secret,
        );
        await client!.probeText(
          markdown: store.defaultMinuteMode == MinuteMode.markdown,
        );
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop<VerifiedTextService>(context, selection);
      }
    } on ProcessingFailure catch (e) {
      if (mounted) setState(() => problem = e.message);
    } catch (_) {
      if (mounted) setState(() => problem = '未能完成验证，请核对节点、密钥、思考强度和输出格式。');
    } finally {
      client?.close();
      client = null;
      if (mounted) setState(() => checking = false);
    }
  }

  Widget _field(
    TextEditingController ctrl,
    String label,
    String hint, {
    bool hidden = false,
  }) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: TextField(
      controller: ctrl,
      enabled: !checking,
      obscureText: hidden,
      keyboardType: ctrl == input || ctrl == output
          ? const TextInputType.numberWithOptions(decimal: true)
          : hidden
          ? TextInputType.visiblePassword
          : TextInputType.url,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      textInputAction: TextInputAction.next,
      onChanged: (v) => setState(() {
        if (ctrl == url) key.clear();
        if (ctrl == url || ctrl == model) {
          input.clear();
          output.clear();
        }
        problem = null;
      }),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        floatingLabelBehavior: FloatingLabelBehavior.always,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => SettingsGuard(
    changed:
        provider != initial.provider ||
        effort != initial.effort ||
        modelId != initial.model ||
        strict != initial.strictSchema ||
        url.text != initial.baseUrl ||
        _priceChanged ||
        key.text.isNotEmpty,
    child: _screen(context),
  );

  Widget _screen(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final options = TextEndpoint.efforts(provider, modelId);
    final local = provider == TextProvider.bailian;
    final custom = provider == TextProvider.custom;
    Widget title(String value) => Padding(
      padding: const EdgeInsets.fromLTRB(2, 18, 0, 10),
      child: Text(
        value,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.bold,
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('纪要服务与思考强度')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            title('文字服务'),
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final choice in TextProvider.values)
                    ListTile(
                      title: Text(choice.label),
                      subtitle: Text(switch (choice) {
                        TextProvider.bailian => '沿用百炼 Key，支持千问和 DeepSeek',
                        TextProvider.deepseek => 'api.deepseek.com · 需独立密钥',
                        TextProvider.custom => '使用自己的 HTTPS 节点和模型 ID',
                      }),
                      trailing: Icon(
                        choice == provider
                            ? Icons.check_circle
                            : Icons.circle_outlined,
                        color: choice == provider
                            ? colors.primary
                            : colors.outline,
                      ),
                      selected: choice == provider,
                      enabled: !checking,
                      onTap: () => _provider(choice),
                    ),
                ],
              ),
            ),
            if (local) ...[
              title(modelId),
              const Text('在上一页的「纪要推理（文本）」中选择百炼模型。'),
            ],
            if (custom) ...[
              _field(url, '接口地址', 'https://example.com/v1'),
              const SizedBox(height: 6),
              Text(
                isBrowser
                    ? '仅通过 HTTPS 直连。服务须允许本站跨域请求。密钥仅在当前页面有效，请只使用可信节点。'
                    : '支持 API 根地址或完整的 /chat/completions 地址。请勿把密钥放在网址中。',
              ),
              _field(model, '模型 ID', '按服务商提供的模型名称填写'),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('严格 JSON Schema'),
                subtitle: const Text(
                  '仅作用于结构化纪要，关闭时使用 JSON Object。自由 Markdown 不指定输出格式。',
                ),
                value: strict,
                onChanged: checking ? null : (v) => setState(() => strict = v),
              ),
            ] else if (!local) ...[
              title('DeepSeek 模型'),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                children: [
                  for (final id in TextEndpoint.deepseekModels)
                    ChoiceChip(
                      label: Text(id),
                      selected: deepseek == id,
                      onSelected: checking
                          ? null
                          : (_) => setState(() {
                              deepseek = id;
                              effort = ThinkingEffort.auto;
                            }),
                    ),
                ],
              ),
            ],
            if (!local)
              _field(
                key,
                '服务专用 API Key',
                reusable ? '已保存，留空沿用' : '仅发送至当前服务',
                hidden: true,
              ),
            if (custom) ...[
              title('参考单价（可选）'),
              const Text('按每百万 Token 填写，缓存按输入单价计算。留空时只记录用量和服务商返回的金额。'),
              _field(currency, '币种代码', 'CNY、USD 等'),
              _field(input, '输入单价', '每百万输入 Token'),
              _field(output, '输出单价', '每百万输出 Token'),
            ],
            title('思考强度'),
            Wrap(
              spacing: 12,
              runSpacing: 10,
              children: [
                for (final level in options)
                  ChoiceChip(
                    label: Text(
                      local && level == ThinkingEffort.auto
                          ? '关闭'
                          : level.label,
                    ),
                    selected: effort == level,
                    onSelected: checking
                        ? null
                        : (_) => setState(() => effort = level),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              options.length == 1
                  ? '当前模型生成结构化纪要时仅支持关闭思考。可改用支持思考的模型。'
                  : '更高强度可能增加等待时间和费用。${local ? '' : '默认由服务商决定。'}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 14),
            Text(
              '录音仅交给百炼转写。逐字稿、纪要和修订对话会发送给选定的文字服务。自由 Markdown 还会发送系统提示词和发言人显示名。更换服务会移除上一个外部服务的本机密钥，并暂停自动处理。',
              style: theme.textTheme.bodySmall?.copyWith(height: 1.6),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(18, 6, 18, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  problem!,
                  style: TextStyle(color: colors.error),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            FilledButton(
              onPressed: checking ? null : _check,
              child: Text(
                checking
                    ? '正在验证…'
                    : _priceOnly
                    ? '更新单价并返回'
                    : local && store.key.isEmpty
                    ? '使用百炼默认设置'
                    : '验证并返回',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
