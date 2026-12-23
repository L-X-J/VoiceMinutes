import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Only safe, localized messages leave the transport layer. API payloads,
/// authorization headers and raw network errors never reach a log or snackbar.
class ProcessingFailure implements Exception {
  const ProcessingFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

enum TextProvider {
  bailian('阿里云百炼'),
  deepseek('DeepSeek 官方'),
  custom('自定义 OpenAI 兼容接口');

  const TextProvider(this.label);
  final String label;
}

enum ThinkingEffort {
  auto('默认'),
  off('关闭'),
  low('低'),
  medium('中'),
  high('高'),
  xhigh('极高'),
  max('最高');

  const ThinkingEffort(this.label);
  final String label;
}

/// Non-secret, immutable settings. The chosen provider's API key is supplied
/// separately to the client and is never part of the settings or checkpoint.
class TextEndpoint {
  const TextEndpoint({
    this.provider = TextProvider.bailian,
    this.model = 'qwen-plus',
    this.baseUrl = '',
    this.effort = ThinkingEffort.auto,
    this.inputPrice,
    this.outputPrice,
    this.currency = 'CNY',
  });

  final TextProvider provider;
  final String model;
  final String baseUrl;
  final ThinkingEffort effort;

  // A pair of optional user-supplied rates per million tokens. Prices are
  // local accounting preferences, never part of the request or cache key.
  final double? inputPrice, outputPrice;
  final String currency;

  static const deepseekModels = ['deepseek-flash', 'deepseek-v4-pro'];
  static const _budgetModels = ['qwen3.7-plus', 'qwen3.7-max', 'qwen3.7-flash'];
  static const _defaultOnly = [ThinkingEffort.auto];

  // Show distinct effective levels only. For instance, Bailian maps medium
  // to high for DeepSeek Pro. Preserve the previous Bailian defaults.
  static List<ThinkingEffort> efforts(TextProvider provider, [String? model]) {
    const deepseek = [
      ThinkingEffort.low,
      ThinkingEffort.high,
      ThinkingEffort.max,
    ];
    return switch (provider) {
      TextProvider.deepseek => const [
        ThinkingEffort.auto,
        ThinkingEffort.off,
        ...deepseek,
      ],
      TextProvider.custom => const [
        ThinkingEffort.auto,
        ThinkingEffort.off,
        ThinkingEffort.low,
        ThinkingEffort.medium,
        ThinkingEffort.high,
        ThinkingEffort.xhigh,
      ],
      TextProvider.bailian => switch (model) {
        'deepseek-v4.1-flash' => const [..._defaultOnly, ...deepseek],
        'deepseek-v4-pro' => const [
          ..._defaultOnly,
          ThinkingEffort.high,
          ThinkingEffort.max,
        ],
        'qwen4-max' => const [
          ..._defaultOnly,
          ThinkingEffort.low,
          ThinkingEffort.high,
          ThinkingEffort.xhigh,
        ],
        'qwen3.8-flash' || 'qwen3.8-max' => const [
          ..._defaultOnly,
          ThinkingEffort.low,
          ThinkingEffort.medium,
          ThinkingEffort.xhigh,
        ],
        _ when _budgetModels.contains(model) => const [
          ..._defaultOnly,
          ThinkingEffort.low,
          ThinkingEffort.medium,
          ThinkingEffort.high,
        ],
        _ => _defaultOnly,
      },
    };
  }

  String get effortLabel =>
      provider == TextProvider.bailian && effort == ThinkingEffort.auto
      ? '默认（关闭）'
      : effort.label;
  String get label => '${provider.label} · $model';

  // The Beijing workspace is resolved by the ASR client. A custom setting
  // can never change the host used with a built-in provider's credentials.
  Uri? get uri => switch (provider) {
    TextProvider.bailian => null,
    TextProvider.deepseek => Uri.https('api.deepseek.com', '/chat/completions'),
    TextProvider.custom => _customUri(baseUrl),
  };

  static Uri _customUri(String value) {
    const invalid = ProcessingFailure('请填写有效的 HTTPS 接口地址，不含账号、密码、查询参数或片段');
    // Reject ambiguous authority/path delimiters before Uri normalizes them.
    if (value.length > 2048 ||
        !RegExp(
          r'^https://[a-zA-Z0-9.\[\]:-]+(?:/[a-zA-Z0-9._~:/+-]*)?$',
          caseSensitive: false,
        ).hasMatch(value) ||
        RegExp(r'/\.{1,2}(/|$)').hasMatch(value)) {
      throw invalid;
    }
    final parsed = Uri.tryParse(value);
    if (parsed == null ||
        parsed.host.isEmpty ||
        parsed.port <= 0 ||
        parsed.port > 65535 ||
        parsed.host.startsWith('.') ||
        parsed.host.contains('..')) {
      throw invalid;
    }
    final base = parsed.path.replaceFirst(RegExp(r'/+$'), '');
    return parsed.replace(
      path: base.endsWith('/chat/completions')
          ? base
          : '$base/chat/completions',
    );
  }

  void validate() {
    if (!RegExp(r'^[a-zA-Z0-9._][a-zA-Z0-9._~@:/+-]{0,255}$').hasMatch(model)) {
      throw const ProcessingFailure('请填写有效的纪要模型 ID，不含空格或换行');
    }
    if (provider == TextProvider.deepseek && !deepseekModels.contains(model)) {
      throw const ProcessingFailure('请选择支持的 DeepSeek 官方模型');
    }
    if (provider == TextProvider.custom) {
      _customUri(baseUrl);
      if (!RegExp(r'^[A-Z]{3}$').hasMatch(currency) ||
          [
            inputPrice,
            outputPrice,
          ].any((p) => p != null && (!p.isFinite || p < 0 || p > 1000000000))) {
        throw const ProcessingFailure('请核对模型单价和币种');
      }
    } else if (baseUrl.isNotEmpty) {
      throw const ProcessingFailure('内置服务不允许更改接入地址');
    }
    if (effort != ThinkingEffort.off &&
        !efforts(provider, model).contains(effort)) {
      throw const ProcessingFailure('当前模型不支持该思考强度，请在设置中重新选择');
    }
  }

  /// Preserve existing default checkpoints. Never copy a custom URL to a
  /// meeting, even if it contains opaque tenant identifiers in the path.
  String get identity {
    if (provider == TextProvider.bailian && effort == ThinkingEffort.auto) {
      return model;
    }
    return _configHash(provider == TextProvider.bailian);
  }

  // Older custom endpoints included a JSON option in their cache key even
  // though it never affected Markdown requests. Match either historical key
  // only for the same provider, model, route and reasoning effort.
  bool matchesCheckpoint(Object? saved) =>
      saved == identity ||
      (provider == TextProvider.custom && saved == _configHash(true));

  String _configHash(bool legacyOption) {
    final config = [
      provider.name,
      model,
      uri?.toString(),
      effort.name,
      legacyOption,
    ];
    return sha256.convert(utf8.encode(jsonEncode(config))).toString();
  }

  Map<String, dynamic> toJson() => {
    'provider': provider.name,
    'model': model,
    'effort': effort.name,
    if (provider == TextProvider.custom) ...{
      'baseUrl': baseUrl,
      'inputPrice': ?inputPrice,
      'outputPrice': ?outputPrice,
      if (inputPrice != null || outputPrice != null || currency != 'CNY')
        'currency': currency,
    },
  };

  factory TextEndpoint.fromJson(Map data) {
    // Fail closed on unknown providers or unsupported settings. A broken
    // preference must never silently send meeting text to another provider.
    if (data case {'provider': String provider, 'model': String model}) {
      final providerId = TextProvider.values.asNameMap()[provider];
      final effort = ThinkingEffort.values
          .asNameMap()[data['effort'] ?? 'auto'];
      final baseUrl = data['baseUrl'] ?? '';
      final inputPrice = data['inputPrice'], outputPrice = data['outputPrice'];
      final currency = data['currency'] ?? 'CNY';
      if (providerId != null &&
          effort != null &&
          baseUrl is String &&
          inputPrice is num? &&
          outputPrice is num? &&
          currency is String) {
        return TextEndpoint(
          provider: providerId,
          model: model,
          baseUrl: baseUrl,
          effort: effort,
          inputPrice: inputPrice?.toDouble(),
          outputPrice: outputPrice?.toDouble(),
          currency: currency,
        )..validate();
      }
    }
    throw const ProcessingFailure('纪要模型配置无效，请在设置中重新选择');
  }

  /// Chat Completions fields, with no SDK-specific extra_body wrapper.
  Map<String, Object> get thinkingParameters {
    final off = effort == ThinkingEffort.off;
    final auto = effort == ThinkingEffort.auto;
    switch (provider) {
      case TextProvider.deepseek:
        return {
          if (!auto) 'thinking': {'type': off ? 'disabled' : 'enabled'},
          if (!auto && !off) 'reasoning_effort': effort.name,
        };
      case TextProvider.custom:
        return {if (!auto) 'reasoning_effort': off ? 'none' : effort.name};
      case TextProvider.bailian:
        if (off || auto) return {'enable_thinking': false, 'temperature': 0.1};
        return {
          'enable_thinking': true,
          if (_budgetModels.contains(model))
            'thinking_budget': switch (effort) {
              ThinkingEffort.low => 1024,
              ThinkingEffort.medium => 4096,
              _ => 16384,
            }
          else
            'reasoning_effort': effort.name,
        };
    }
  }
}
