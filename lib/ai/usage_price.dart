import 'catalog.dart';
import 'text_endpoint.dart';

/// Effective rates for **one** model request. Never resolve these again when
/// displaying historical usage. Sources and exceptions: docs/models-prices.md.
class PriceSnapshot {
  const PriceSnapshot({
    required this.currency,
    required this.source,
    this.input,
    this.output,
    this.cached,
    this.perSecond,
  });

  final String currency, source;
  // Per million tokens, except for duration-priced speech models.
  final double? input, output, cached, perSecond;

  String get label {
    String n(double v) =>
        double.parse(v.toStringAsPrecision(12))
            .toString()
            .replaceFirst(RegExp(r'\.0$'), '');
    final units = perSecond != null
        ? '${n(perSecond!)} $currency/秒'
        : [
            '输入 ${n(input!)}',
            if (cached != null) '缓存命中 ${n(cached!)}',
            '输出 ${n(output!)} $currency/百万 Token',
          ].join(' · ');
    return '$source · $units';
  }

  Map<String, dynamic> toJson() => {
    'currency': currency,
    'source': source,
    'input': ?input,
    'output': ?output,
    'cached': ?cached,
    'perSecond': ?perSecond,
  };

  factory PriceSnapshot.fromJson(Map data) {
    final snapshot = PriceSnapshot(
      currency: data['currency'],
      source: data['source'],
      input: (data['input'] as num?)?.toDouble(),
      output: (data['output'] as num?)?.toDouble(),
      cached: (data['cached'] as num?)?.toDouble(),
      perSecond: (data['perSecond'] as num?)?.toDouble(),
    );
    if (snapshot.perSecond == null &&
            (snapshot.input == null || snapshot.output == null) ||
        !RegExp(r'^[A-Z]{3}$').hasMatch(snapshot.currency) ||
        snapshot.source.length > 80 ||
        [
          snapshot.input,
          snapshot.output,
          snapshot.cached,
          snapshot.perSecond,
        ].any((v) => v != null && (!v.isFinite || v < 0))) {
      throw const FormatException('单价快照无效');
    }
    return snapshot;
  }

  double? cost({
    int? inputTokens,
    int? outputTokens,
    int? cachedTokens,
    int? durationMs,
  }) {
    if (perSecond != null) {
      return durationMs == null ? null : durationMs * perSecond! / 1000;
    }
    if (inputTokens == null || outputTokens == null) return null;
    final hits = cachedTokens ?? 0;
    if (hits > inputTokens || hits > 0 && cached == null) return null;
    return ((inputTokens - hits) * input! +
            hits * (cached ?? 0) +
            outputTokens * output!) /
        1000000;
  }

  /// Beijing non-Batch, standard list prices. K = 1000 here. Time-of-day
  /// bands are evaluated at the response, independent of the device timezone.
  static PriceSnapshot? resolve(
    TextEndpoint endpoint, {
    required int? inputTokens,
    required DateTime at,
    bool thinking = false,
  }) {
    final model = endpoint.model;
    final bj = at.toUtc().add(const Duration(hours: 8));
    const checked = '2026-12-14';
    if (endpoint.provider == TextProvider.custom) {
      final i = endpoint.inputPrice, o = endpoint.outputPrice;
      if (i == null || o == null) return null;
      // A custom rate has no separate cache discount.
      return PriceSnapshot(
        currency: endpoint.currency,
        source: '自定义单价',
        input: i,
        output: o,
        cached: i,
      );
    }
    if (endpoint.provider == TextProvider.deepseek) {
      if (!TextEndpoint.deepseekModels.contains(model)) return null;
      final peak =
          bj.weekday <= DateTime.friday &&
          (bj.hour >= 9 && bj.hour < 12 || bj.hour >= 14 && bj.hour < 18);
      final factor = peak ? 1 : .5;
      final pro = model == 'deepseek-v4-pro';
      return PriceSnapshot(
        currency: 'CNY',
        source: 'DeepSeek $checked · ${peak ? "高峰（未扣节假日）" : "空闲"}',
        input: (pro ? 9.0 : 2.0) * factor,
        output: (pro ? 27.0 : 8.0) * factor,
        cached: (pro ? .3 : .04) * factor,
      );
    }
    const base = '百炼北京 $checked';
    // Historical models. Knowing their billing unit doesn't enable any
    // obsolete transcription protocol, or manufacture usage for old meetings.
    if (model == 'qwen-audio-3.0-asr-flash' ||
        model == 'qwen-audio-3.0-asr-flash-filetrans') {
      return const PriceSnapshot(
        currency: 'CNY',
        source: base,
        perSecond: .00022,
      );
    }
    final first = ModelCatalog.firstTier(model);
    if (first == null) return null;
    final count = inputTokens ?? 0;
    if (count > 1000000 && ModelCatalog.isText(model)) return null;
    var i = first.input, o = first.output;
    var source = first.online ? '百炼北京 · 在线首档' : base;
    if (model == 'deepseek-v4.1-flash') {
      final peak = bj.hour >= 8 && bj.hour < 22;
      i = peak ? 2 : 1;
      o = peak ? 8 : 4;
      source = '$base · ${peak ? "忙时" : "闲时"}';
    } else if (model == 'qwen-plus' || model == 'qwen-plus-latest') {
      if (count > 256000) {
        i = 4.8;
        o = thinking ? 64 : 48;
        source = '$base · 第三档';
      } else if (count > 128000) {
        i = 2.4;
        o = thinking ? 24 : 20;
        source = '$base · 第二档';
      } else if (thinking) {
        i = .8;
        o = 8;
        source = '$base · 思考';
      }
    } else if (model == 'qwen3.7-plus' && count > 256000) {
      i = 6;
      o = 24;
      source = '$base · 第二档';
    } else if (model == 'qwen3.6-flash' && count > 256000) {
      i = 4.8;
      o = 28.8;
      source = '$base · 第二档';
    } else if (model == 'qwen3.7-flash' || model == 'qwen-flash') {
      final recent = model == 'qwen3.7-flash';
      if (count > 256000) {
        i = 1.2;
        o = recent ? 4.8 : 12;
        source = '$base · 第三档';
      } else if (count > (recent ? 32000 : 128000)) {
        i = .6;
        o = recent ? 2.4 : 6;
        source = '$base · 第二档';
      }
    }
    // Only apply published implicit-cache ratios. Several models have
    // console-only rates. A reported hit then precludes a reliable subtotal.
    final onlineCache =
        first.online &&
            i == first.input &&
            o == first.output &&
            model != 'deepseek-v4.1-flash'
        ? first.cached
        : null;
    final cache =
        onlineCache ??
        switch (model) {
          'qwen3.7-max' ||
          'qwen3.7-plus' ||
          'qwen-plus' ||
          'qwen3.7-flash' ||
          'qwen-flash' => i * .2,
          'deepseek-v4.1-flash' => i * .02,
          _ => null,
        };
    return PriceSnapshot(
      currency: 'CNY',
      source: source,
      input: i,
      output: o,
      cached: cache,
    );
  }
}
