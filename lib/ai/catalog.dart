import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'transport_native.dart'
    if (dart.library.js_interop) 'transport_web.dart';

import 'text_endpoint.dart' show ProcessingFailure;

/// Beijing, normal (non-Batch) first-tier rates. See docs/models-prices.md.
class _Rate {
  const _Rate(this.input, this.output, [this.cached]);
  final double input;
  final double output;
  final double? cached;
}

class ModelCatalog {
  const ModelCatalog({required this.asr, required this.text});
  final List<String> asr;
  final List<String> text;

  static const filetransAsr = 'qwen-audio-3.1-asr-flash-filetrans';
  static const flashAsr = 'qwen-audio-3.1-asr-flash';
  static const understandingAsr = 'qwen-audio-3.1-understanding';
  static const defaultAsr = filetransAsr;
  static const defaultText = 'qwen-plus';
  static const pricingNote =
      '北京地域人民币参考价，优先使用本次查询的标准首档价，内置价核对日期为 2026-12-14。'
      '转写每分钟按 780 个音频输入、310 个文本输出 Token 估算，音频理解另计 30 个提示词输入 Token。'
      '每分钟合计价以结构化纪要为例，按输入 2000、输出 500 Token 估算。'
      '自由 Markdown 在处理前按提示词、逐字稿和预计输出单独估算。'
      '实际费用受语速、文本长度、阶梯、重试与折扣影响，以百炼账单为准。';

  static const _speech = {
    filetransAsr: _Rate(.8, 2.7),
    understandingAsr: _Rate(6, 2.7),
    flashAsr: _Rate(.8, 2.7),
  };
  static const _chat = {
    defaultText: _Rate(.8, 2),
    'qwen-plus-latest': _Rate(.8, 2),
    'qwen-flash': _Rate(.15, 1.5),
    'qwen3.6-flash': _Rate(1.2, 7.2),
    'qwen3.7-flash': _Rate(.2, .8),
    'qwen3.8-flash': _Rate(.8, 2.7),
    'qwen3.7-plus': _Rate(2, 8),
    'qwen3.7-max': _Rate(12, 36),
    'qwen3.8-max': _Rate(12, 36),
    'qwen4-max': _Rate(10, 30),
    'deepseek-v4.1-flash': _Rate(2, 8),
    'deepseek-v4-pro': _Rate(12, 24),
  };
  // No credentials or model descriptions are cached. Replace the whole
  // price set only when every page has been read and checked.
  static Map<String, _Rate> _rates = const {};

  static ModelCatalog offline() => ModelCatalog(
    asr: List.unmodifiable(_speech.keys),
    text: List.unmodifiable(_chat.keys),
  );

  static bool isAsr(String id) => _speech.containsKey(id);

  /// Enforce one request per recording. For Filetrans we use the two-hour
  /// recommendation for diarization, not the service's generic file limit.
  static int maxAudioMinutes(String model) => switch (model) {
    filetransAsr => 120,
    understandingAsr => 10,
    flashAsr => 5,
    _ => 0,
  };

  // Family names and dated variants do not establish support for the
  // structured-output contract. New selections also run a schema probe.
  static bool isText(String id) => _chat.containsKey(id);

  static _Rate? _rate(String id) => _rates[id] ?? _speech[id] ?? _chat[id];

  /// A dynamic first tier cannot be applied to another tier or time band.
  static ({double input, double output, double? cached, bool online})?
  firstTier(String id) {
    final r = _rate(id);
    if (r == null) return null;
    return (
      input: r.input,
      output: r.output,
      cached: r.cached,
      online: _rates.containsKey(id),
    );
  }

  static String price(String id) {
    final rate = _rate(id);
    if (rate == null) return '暂无参考价格';
    String n(double v) => v.toString().replaceFirst(RegExp(r'\.0$'), '');
    final suffix = _rates.containsKey(id) ? ' · 在线' : ' · 内置';
    return '输入 ${n(rate.input)}、输出 ${n(rate.output)} 元/百万 Token$suffix';
  }

  static double? textCost(String id, int inputTokens, int outputTokens) {
    final rate = _rate(id);
    if (rate == null || !isText(id)) return null;
    return (inputTokens * rate.input + outputTokens * rate.output) / 1000000;
  }

  static double? perMinute(String id) {
    final r = _rate(id);
    if (r == null) return null;
    final (prompt, answer) = switch (id) {
      filetransAsr || flashAsr => (780, 310),
      understandingAsr => (810, 310),
      _ => (2000, 500),
    };
    return (prompt * r.input + answer * r.output) / 1000000;
  }

  static double? combinedPerMinute(String asr, String text) {
    final a = perMinute(asr);
    final t = perMinute(text);
    if (!isAsr(asr) || !isText(text) || a == null || t == null) return null;
    return a + t;
  }

  static Future<ModelCatalog> fetch(
    String key,
    String workspace, {
    http.Client? client,
  }) async {
    final id = workspace.trim();
    if (id.isNotEmpty && !RegExp(r'^llm-[a-z0-9-]{1,59}$').hasMatch(id)) {
      throw const ProcessingFailure('请核对北京业务空间 ID');
    }
    if (!RegExp(r'^[!-~]{1,512}$').hasMatch(key.trim())) {
      throw const ProcessingFailure('请先填写有效的百炼 API Key');
    }
    final host = id.isEmpty
        ? 'dashscope.aliyuncs.com'
        : '$id.cn-beijing.maas.aliyuncs.com';
    final transport = client ?? cloudClient(8);
    try {
      final loader = _Loader(transport, key.trim(), host);
      final result = await loader.load().timeout(const Duration(seconds: 25));
      _rates = loader.rates;
      return result;
    } on ProcessingFailure {
      rethrow;
    } on TimeoutException {
      throw const ProcessingFailure('模型列表查询超时，请稍后重试');
    } on FormatException {
      throw const ProcessingFailure('百炼返回的模型列表格式异常');
    } on Exception {
      throw const ProcessingFailure('未能获取模型列表，请检查网络连接');
    } finally {
      if (client == null) transport.close();
    }
  }
}

class _Loader {
  _Loader(this.client, this.key, this.host);
  final http.Client client;
  final String key;
  final String host;
  final rates = <String, _Rate>{};
  final _asr = <String>{};
  final _text = <String>{};

  static _Rate? _price(dynamic bands) {
    if (bands is! List) return null;
    for (final band in bands.whereType<Map>()) {
      final range = (band['range_name'] ?? '')
          .toString()
          .toLowerCase()
          .replaceAll(' ', '');
      if (!(range == 'default' ||
          range.startsWith('0<') ||
          range.startsWith('input<') ||
          (range.isEmpty && bands.length == 1))) {
        continue;
      }
      final entries = band['prices'];
      if (entries is! List) continue;
      double? input, output, cached;
      for (final item in entries.whereType<Map>()) {
        if ((item['time_band'] ?? 'standard') != 'standard') continue;
        if (!const [null, 'CNY', 'RMB', '元'].contains(item['currency'])) {
          continue;
        }
        final unit = item['price_unit'].toString().toLowerCase().replaceAll(
          ' ',
          '',
        );
        final price = double.tryParse(item['price'].toString());
        if (price == null ||
            !price.isFinite ||
            price < 0 ||
            price > 1000000000) {
          continue;
        }
        if (!const [
          '每百万tokens',
          '每百万token',
          '元/百万token',
          '元/百万tokens',
        ].contains(unit)) {
          continue;
        }
        if (item['type'] == 'cached_token') cached = price;
        if (item['type'] == 'input_token') input = price;
        if (item['type'] == 'output_token') output = price;
      }
      if (input != null && output != null) return _Rate(input, output, cached);
    }
    return null;
  }

  void _add(dynamic row) {
    if (row is! Map) return;
    final id = row['model'] ?? row['id'];
    if (id is! String) return;
    final speech = ModelCatalog.isAsr(id);
    if (!speech && !ModelCatalog.isText(id)) return;
    // The native audio protocols are allowlisted by exact model ID.
    // Understanding may be classified as text generation or multimodal,
    // rather than ASR, with incomplete modality tags in older catalogs.
    if (!speech) {
      final capabilities = row['capabilities'];
      if (capabilities is List &&
          capabilities.isNotEmpty &&
          !capabilities.contains('TG')) {
        return;
      }
      final metadata = row['inference_metadata'];
      if (metadata is Map) {
        for (final field in ['request_modality', 'response_modality']) {
          final values = metadata[field];
          if (values is List && values.isNotEmpty && !values.contains('Text')) {
            return;
          }
        }
      }
    }
    final offline = row['inference_offline_info'];
    if (offline is Map && offline['offline_time'] is String) {
      final end = DateTime.tryParse(offline['offline_time']);
      if (end != null && end.isBefore(DateTime.now())) return;
    }
    (speech ? _asr : _text).add(id);
    final rate = _price(row['prices']);
    if (rate != null) rates[id] = rate;
  }

  Future<ModelCatalog> load() async {
    var seen = 0;
    for (var page = 1; ; page++) {
      if (page > 50) throw const ProcessingFailure('模型列表页数异常，请稍后再试');
      var data = await _get(
        Uri.https(host, '/api/v1/models', {
          'language': 'zh-CN',
          // Do not pre-filter by capability: audio understanding spans categories.
          'supports': 'inference',
          'page_no': '$page',
          'page_size': '20',
        }),
        fallback: page == 1,
      );
      data ??= await _get(Uri.https(host, '/compatible-mode/v1/models'));
      if (data case {'data': List rows}) {
        for (final row in rows) {
          _add(row);
        }
        break;
      }
      if (data case {'output': {'models': List rows, 'total': int total}}) {
        if (data['success'] == false || total < 0) {
          throw const FormatException();
        }
        for (final row in rows) {
          _add(row);
        }
        seen += rows.length;
        if (seen >= total) break;
        if (rows.isEmpty || (data['output']['page_no'] ?? page) != page) {
          throw const FormatException();
        }
        continue;
      }
      throw const FormatException();
    }
    if (_asr.isEmpty && _text.isEmpty) {
      throw const ProcessingFailure('百炼未返回兼容的转写或纪要模型');
    }
    return ModelCatalog(
      asr: List.unmodifiable(ModelCatalog._speech.keys.where(_asr.contains)),
      text: List.unmodifiable(_text),
    );
  }

  Future<Map<String, dynamic>?> _get(Uri url, {bool fallback = false}) async {
    final req = http.Request('GET', url)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer $key';
    final reply = await client.send(req);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in reply.stream) {
      if (bytes.length + chunk.length > 2 * 1024 * 1024) {
        throw const FormatException();
      }
      bytes.add(chunk);
    }
    final status = reply.statusCode;
    if (status != 200) {
      if (fallback && const [400, 404, 405].contains(status)) return null;
      final message = switch (status) {
        401 => '百炼密钥无效，请核对北京地域 Key',
        403 => '请检查百炼业务空间及模型访问权限',
        429 => '百炼查询过于频繁，请稍后重试',
        >= 300 && < 400 => '已阻止模型查询重定向',
        _ => '暂时无法获取模型列表',
      };
      throw ProcessingFailure('$message（$status）');
    }
    final result = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (result is! Map<String, dynamic>) throw const FormatException();
    return result;
  }
}
