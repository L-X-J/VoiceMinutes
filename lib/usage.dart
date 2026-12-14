import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'ai/catalog.dart';
import 'ai/text_endpoint.dart';
import 'ai/usage_price.dart';

export 'ai/usage_price.dart';

enum UsageStage {
  asr('语音转写'),
  proofread('逐字稿校对'),
  decisions('提取决议和提案'),
  actions('提取待办'),
  verify('核查原文证据'),
  merge('汇总结构化纪要'),
  markdownPart('Markdown 分段整理'),
  markdown('自由 Markdown'),
  markdownMerge('汇总 Markdown 纪要'),
  revision('对话修订');

  const UsageStage(this.label);
  final String label;
}

enum UsageStatus {
  success('完成'),
  failed('未完成'),
  cancelled('已停止');

  const UsageStatus(this.label);
  final String label;
}

enum AmountSource {
  charged('服务商返回扣费'),
  reference('参考费用'),
  estimated('估算费用'),
  unknown('暂无价格信息');

  const AmountSource(this.label);
  final String label;
}

enum UsageSource {
  api('服务商返回用量'),
  estimated('服务商未返回用量，按本地时长估算'),
  unknown('服务商未返回用量');

  const UsageSource(this.label);
  final String label;
}

/// A closed schema: never serialize a response map, messages, URLs, API keys,
/// provider request IDs or arbitrary extension fields into a meeting.
class UsageRecord {
  const UsageRecord({
    required this.id,
    required this.taskId,
    required this.meetingId,
    required this.mode,
    required this.time,
    required this.stage,
    required this.provider,
    required this.model,
    required this.status,
    this.inputTokens,
    this.outputTokens,
    this.totalTokens,
    this.cachedTokens,
    this.cacheMissTokens,
    this.reasoningTokens,
    this.audioTokens,
    this.durationMs,
    this.price,
    this.amount,
    this.currency,
    this.amountSource = AmountSource.unknown,
    this.usageSource = UsageSource.unknown,
  });

  final String id, taskId, meetingId, mode, model;
  final DateTime time;
  final UsageStage stage;
  final TextProvider provider;
  final UsageStatus status;
  final int? inputTokens,
      outputTokens,
      totalTokens,
      cachedTokens,
      cacheMissTokens,
      reasoningTokens,
      audioTokens,
      durationMs;
  final PriceSnapshot? price;
  final double? amount;
  final String? currency;
  final AmountSource amountSource;
  final UsageSource usageSource;

  bool get estimated =>
      amountSource == AmountSource.estimated ||
      usageSource == UsageSource.estimated;

  String get costLabel {
    final value = amount;
    if (value == null) {
      if (usageSource == UsageSource.unknown) return usageSource.label;
      if (price != null && (cachedTokens ?? 0) > 0 && price!.cached == null) {
        return '暂无缓存价格信息';
      }
      return price == null ? '暂无价格信息' : '用量不完整，费用未知';
    }
    final symbol = switch (currency) {
      'CNY' => '¥',
      'USD' => 'US\$',
      _ => '$currency ',
    };
    final money = value > 0 && value < .000001
        ? '<${symbol}0.000001'
        : '$symbol${value.toStringAsFixed(6)}';
    return '${amountSource.label} $money';
  }

  String get summary => [
    if (durationMs != null) '音频 ${(durationMs! / 1000).toStringAsFixed(1)} 秒',
    if (inputTokens != null) '输入 $inputTokens Token',
    if (outputTokens != null) '输出 $outputTokens Token',
    if (inputTokens == null && outputTokens == null && totalTokens != null)
      '$totalTokens Token',
    if (usageSource != UsageSource.api && amount != null) usageSource.label,
    costLabel,
  ].join(' · ');

  Map<String, dynamic> toJson() => {
    'id': id,
    'taskId': taskId,
    'meetingId': meetingId,
    'mode': mode,
    'model': model,
    'time': time.toUtc().toIso8601String(),
    'stage': stage.name,
    'provider': provider.name,
    'status': status.name,
    'inputTokens': ?inputTokens,
    'outputTokens': ?outputTokens,
    'totalTokens': ?totalTokens,
    'cachedTokens': ?cachedTokens,
    'cacheMissTokens': ?cacheMissTokens,
    'reasoningTokens': ?reasoningTokens,
    'audioTokens': ?audioTokens,
    'durationMs': ?durationMs,
    'price': ?price?.toJson(),
    'amount': ?amount,
    'currency': ?currency,
    'amountSource': amountSource.name,
    'usageSource': usageSource.name,
  };

  factory UsageRecord.fromJson(Map data) {
    int? count(String key) {
      final v = data[key];
      if (v == null || v is int && v >= 0 && v <= _limit) return v;
      throw const FormatException('用量数值无效');
    }

    final amount = data['amount'];
    final currency = data['currency'];
    final amountSource = AmountSource.values.byName(data['amountSource']);
    if (amount != null &&
            (amount is! num ||
                !amount.isFinite ||
                amount < 0 ||
                currency is! String ||
                !_currency.hasMatch(currency)) ||
        (amount == null) != (amountSource == AmountSource.unknown)) {
      throw const FormatException('费用信息无效');
    }
    return UsageRecord(
      id: data['id'],
      taskId: data['taskId'],
      meetingId: data['meetingId'],
      mode: data['mode'],
      model: data['model'],
      time: DateTime.parse(data['time']).toUtc(),
      stage: UsageStage.values.byName(data['stage']),
      provider: TextProvider.values.byName(data['provider']),
      status: UsageStatus.values.byName(data['status']),
      inputTokens: count('inputTokens'),
      outputTokens: count('outputTokens'),
      totalTokens: count('totalTokens'),
      cachedTokens: count('cachedTokens'),
      cacheMissTokens: count('cacheMissTokens'),
      reasoningTokens: count('reasoningTokens'),
      audioTokens: count('audioTokens'),
      durationMs: count('durationMs'),
      price: data['price'] == null
          ? null
          : PriceSnapshot.fromJson(data['price']),
      amount: amount?.toDouble(),
      currency: currency,
      amountSource: amountSource,
      usageSource: UsageSource.values.byName(data['usageSource']),
    );
  }

  static List<UsageRecord> readList(Object? raw) {
    if (raw == null) return [];
    if (raw is! List) throw const FormatException('用量记录无效');
    final byId = <String, UsageRecord>{};
    for (final row in raw) {
      if (row is! Map) throw const FormatException('用量记录无效');
      final record = UsageRecord.fromJson(row);
      final previous = byId[record.id];
      if (previous == null || _improves(previous, record)) {
        byId[record.id] = record;
      }
    }
    return byId.values.toList();
  }

  // A resumed Filetrans poll can fill in missing usage. A duplicate or a
  // failed download must not change an existing price or erase a charge.
  static bool _improves(UsageRecord old, UsageRecord next) {
    if (old.amountSource == AmountSource.charged) return false;
    if (next.amountSource == AmountSource.charged) return true;
    if (old.usageSource == UsageSource.api) {
      return next.usageSource == UsageSource.api &&
          old.amount == null &&
          next.amount != null;
    }
    if (next.usageSource == UsageSource.api) return true;
    return old.usageSource == UsageSource.unknown &&
        (next.usageSource == UsageSource.estimated ||
            old.status != UsageStatus.success &&
                next.status == UsageStatus.success);
  }

  static bool upsert(List<UsageRecord> rows, UsageRecord record) {
    final index = rows.indexWhere((row) => row.id == record.id);
    if (index == -1) {
      rows.add(record);
    } else if (_improves(rows[index], record)) {
      rows[index] = record;
    } else {
      return false;
    }
    return true;
  }
}

String _id() {
  final rng = Random.secure();
  return base64Url
      .encode(List.generate(16, (_) => rng.nextInt(256)))
      .replaceAll('=', '');
}

class UsageSession {
  UsageSession({
    required this.meetingId,
    required this.mode,
    required this.onRecord,
    this.revision = false,
    String? taskId,
  }) : taskId = taskId ?? _id();

  final String meetingId, mode, taskId;
  final bool revision;
  final FutureOr<void> Function(UsageRecord record) onRecord;

  UsageCall start(
    TextEndpoint endpoint,
    UsageStage stage, {
    int? localDurationMs,
  }) => UsageCall._(
    this,
    endpoint,
    revision ? UsageStage.revision : stage,
    localDurationMs,
  );
}

const _limit = 1000000000000;
final _currency = RegExp(r'^[A-Z]{3}$');

num? _number(Object? v) {
  if (v is String && v.length <= 32) v = num.tryParse(v);
  return v is num && v.isFinite && v >= 0 && v <= _limit ? v : null;
}

int? _count(Object? v) {
  final n = _number(v);
  return n != null && n.truncate() == n ? n.toInt() : null;
}

Map _map(Object? v) => v is Map ? v : const {};

/// One transport attempt, including all SSE frames. Counters are cumulative
/// snapshots (last valid field wins), not independent charges per frame.
class UsageCall {
  UsageCall._(
    this._session,
    this._endpoint,
    this._stage,
    this._localDurationMs,
  );

  final UsageSession _session;
  final TextEndpoint _endpoint;
  final UsageStage _stage;
  final int? _localDurationMs;
  final DateTime _time = DateTime.now().toUtc();
  String _callId = _id();
  int? _input, _output, _total, _hit, _miss, _reasoning, _audio, _duration;
  double? _charge;
  String? _chargeCurrency;
  bool _finished = false;

  void identifyFileTask(String taskId) {
    _callId = sha256
        .convert(utf8.encode('file:${_session.meetingId}:$taskId'))
        .toString();
  }

  bool get hasUsage =>
      _input != null ||
      _output != null ||
      _total != null ||
      _hit != null ||
      _miss != null ||
      _reasoning != null ||
      _audio != null ||
      _duration != null ||
      _charge != null;

  void absorb(Object? frame) {
    if (_finished || frame is! Map) return;
    final u = _map(frame['usage'] ?? _map(frame['output'])['usage']);
    final ip = _map(u['prompt_tokens_details'] ?? u['input_tokens_details']);
    final op = _map(
      u['completion_tokens_details'] ?? u['output_tokens_details'],
    );
    _input = _count(u['prompt_tokens'] ?? u['input_tokens']) ?? _input;
    _output = _count(u['completion_tokens'] ?? u['output_tokens']) ?? _output;
    _total = _count(u['total_tokens']) ?? _total;
    _hit =
        _count(
          u['prompt_cache_hit_tokens'] ??
              u['cache_hit_tokens'] ??
              ip['cached_tokens'] ??
              u['cached_tokens'],
        ) ??
        _hit;
    _miss =
        _count(u['prompt_cache_miss_tokens'] ?? u['cache_miss_tokens']) ??
        _miss;
    _reasoning =
        _count(op['reasoning_tokens'] ?? u['reasoning_tokens']) ?? _reasoning;
    _audio = _count(ip['audio_tokens'] ?? u['audio_tokens']) ?? _audio;
    if (_stage == UsageStage.asr) {
      final seconds = _number(
        u['duration'] ?? u['audio_duration'] ?? u['duration_seconds'],
      );
      _duration =
          _count(u['duration_ms'] ?? u['audio_duration_ms']) ??
          (seconds == null || seconds > _limit / 1000
              ? null
              : (seconds * 1000).round()) ??
          _duration;
    }
    // A generic 'cost', a balance or a currency-less value is not evidence
    // that money was debited. Keep only explicit charged amounts.
    for (final data in [_map(frame['billing']), _map(u['billing']), u, frame]) {
      final value = _number(
        data['charged_amount'] ??
            data['billed_amount'] ??
            data['actual_charge'] ??
            data['deducted_amount'],
      );
      final currency = data['currency'];
      if (value != null && currency is String && _currency.hasMatch(currency)) {
        _charge = value.toDouble();
        _chargeCurrency = currency;
        break;
      }
    }
  }

  Future<void> finish(UsageStatus status) async {
    if (_finished) return;
    _finished = true;
    int? sum(int? a, int? b) =>
        a == null || b == null || a + b > _limit ? null : a + b;
    final rawInput = _input ?? sum(_hit, _miss);
    final total = _total ?? sum(rawInput, _output);
    final input =
        rawInput ??
        (total != null && _output != null && total >= _output!
            ? total - _output!
            : null);
    final output =
        _output ??
        (input != null && total != null && total >= input
            ? total - input
            : null);
    final hits =
        _hit ??
        (input != null && _miss != null && input >= _miss!
            ? input - _miss!
            : null);
    final price = PriceSnapshot.resolve(
      _endpoint,
      inputTokens: input,
      at: DateTime.now(),
      thinking:
          (_reasoning ?? 0) > 0 ||
          _endpoint.thinkingParameters['enable_thinking'] == true,
    );
    final localOnly =
        _stage == UsageStage.asr &&
        status == UsageStatus.success &&
        !hasUsage &&
        ModelCatalog.isAsr(_endpoint.model) &&
        _localDurationMs != null;
    final duration = localOnly ? _localDurationMs : _duration;
    final measured =
        input != null ||
        output != null ||
        total != null ||
        _hit != null ||
        _miss != null ||
        _duration != null ||
        _audio != null ||
        _reasoning != null;
    final consistent =
        input == null ||
        ((_miss ?? 0) <= input &&
            (hits == null || _miss == null || hits + _miss! == input));
    var amount =
        _charge ??
        (consistent
            ? price?.cost(
                inputTokens: input,
                outputTokens: output,
                cachedTokens: hits,
                durationMs: duration,
              )
            : null);
    // A duration for a token-priced model allows only the same rough
    // preflight estimate. It does not establish any actual token counts.
    var estimate = localOnly;
    if (amount == null &&
        duration != null &&
        duration > 0 &&
        status == UsageStatus.success &&
        input == null &&
        output == null &&
        total == null) {
      final perMinute = ModelCatalog.perMinute(_endpoint.model);
      if (perMinute != null) {
        estimate = true;
        amount = perMinute * duration / 60000;
      }
    }
    final record = UsageRecord(
      id: _callId,
      taskId: _session.taskId,
      meetingId: _session.meetingId,
      mode: _session.mode,
      time: _time,
      stage: _stage,
      model: _endpoint.model,
      provider: _endpoint.provider,
      status: status,
      inputTokens: input,
      outputTokens: output,
      totalTokens: total,
      cachedTokens: hits,
      cacheMissTokens: _miss,
      reasoningTokens: _reasoning,
      audioTokens: _audio,
      durationMs: duration,
      price: price,
      amount: amount,
      currency: _chargeCurrency ?? price?.currency,
      amountSource: amount == null
          ? AmountSource.unknown
          : _charge != null
          ? AmountSource.charged
          : estimate
          ? AmountSource.estimated
          : AmountSource.reference,
      usageSource: measured
          ? UsageSource.api
          : localOnly
          ? UsageSource.estimated
          : UsageSource.unknown,
    );
    await _session.onRecord(record);
  }
}
