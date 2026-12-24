import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter/services.dart';

import '../ai/text_endpoint.dart';

class AppleContextExceeded implements Exception {
  const AppleContextExceeded();
}

enum AppleMinutesStatus {
  available('Apple 智能端侧模型已就绪，支持简体中文。'),
  os('本机生成纪要需要 iOS 26 或更高版本。'),
  device('系统当前未向声笺开放端侧模型（deviceNotEligible）。请检查 Apple 智能设置、地区和可用空间。'),
  disabled('请先在系统设置中开启 Apple 智能。'),
  notReady('Apple 智能模型尚未就绪，请稍后再试。'),
  language('本机模型暂不支持逐字稿或纪要使用的语言。'),
  unavailable('暂时无法确认本机模型状态。');

  const AppleMinutesStatus(this.message);
  final String message;

  String get diagnosticCode => switch (this) {
    device => 'deviceNotEligible',
    disabled => 'appleIntelligenceNotEnabled',
    notReady => 'modelNotReady',
    os => 'requiresIOS26',
    _ => name,
  };

  static AppleMinutesStatus? fromCode(Object? code) {
    for (final status in values) {
      if (status.name == code) return status;
    }
    return null;
  }
}

/// One identifier for an entire serial run. A delayed cancellation cannot
/// affect the next meeting. Never forward raw framework messages or details.
class AppleMinutesModel {
  AppleMinutesModel(this._id);

  static const _channel = MethodChannel('vm/apple_minutes');
  static final _changes = StreamController<void>.broadcast();
  static final _events = <String>[];

  // Only fixed outcomes go into the in-memory log. Never record arguments,
  // exception messages/details, identifiers, or model output.
  static void _record(String stage, String code) {
    final outcome =
        AppleMinutesStatus.fromCode(code)?.diagnosticCode ??
        switch (code) {
          'ok' ||
          'context' ||
          'instructions' ||
          'busy' ||
          'refused' ||
          'cancelled' ||
          'invalid' ||
          'missingPlugin' ||
          'platformError' ||
          'invalidReply' ||
          'timeout' => code,
          _ => 'failed',
        };
    final entry = '${DateTime.now().toUtc().toIso8601String()} $stage=$outcome';
    if (_events.length == 16) _events.removeAt(0);
    _events.add(entry);
    if (kDebugMode) debugPrint('[AppleMinutes] $entry');
  }

  static Stream<void> get availabilityChanges {
    if (!_changes.hasListener) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'availabilityChanged') _changes.add(null);
      });
    }
    return _changes.stream;
  }

  static Future<AppleMinutesStatus> availability() async {
    try {
      final code = await _channel
          .invokeMethod<Object>('availability')
          .timeout(const Duration(seconds: 3));
      final status = AppleMinutesStatus.fromCode(code);
      _record('availability', status?.name ?? 'invalidReply');
      return status ?? AppleMinutesStatus.unavailable;
    } on PlatformException {
      _record('availability', 'platformError');
    } on MissingPluginException {
      _record('availability', 'missingPlugin');
    } on TimeoutException {
      _record('availability', 'timeout');
    }
    return AppleMinutesStatus.unavailable;
  }

  static Future<String> diagnostics() async {
    final report = StringBuffer('声笺 · AppleMinutes\n');
    try {
      final data = await _channel
          .invokeMethod<Object>('diagnostics')
          .timeout(const Duration(seconds: 3));
      final status = AppleMinutesStatus.fromCode(
        data is Map ? data['status'] : null,
      );
      _record('diagnostics', status?.name ?? 'invalidReply');
      if (data is Map && status != null) {
        String field(String key) {
          final value = data[key];
          return value is String &&
                  RegExp(r'^[a-zA-Z0-9.,_-]{1,32}$').hasMatch(value)
              ? value
              : 'unknown';
        }

        final writing = data['writingToolsSupported'];
        // The preflight only checks zh-Hans after .availability == .available.
        final chinese = switch (status) {
          AppleMinutesStatus.available => 'true',
          AppleMinutesStatus.language => 'false',
          _ => 'notChecked',
        };
        report
          ..writeln('app=${field('appVersion')} (${field('build')})')
          ..writeln('model=${field('model')} iOS=${field('iOS')}')
          ..writeln('language=${field('language')} region=${field('region')}')
          ..writeln(
            'writingToolsSupported=${writing is bool ? writing : 'unknown'}',
          )
          ..writeln(
            'SystemLanguageModel.default.availability=${status == AppleMinutesStatus.language ? 'available' : status.diagnosticCode}',
          )
          ..writeln('supportsLocale(zh-Hans)=$chinese');
      }
    } on PlatformException {
      _record('diagnostics', 'platformError');
    } on MissingPluginException {
      _record('diagnostics', 'missingPlugin');
    } on TimeoutException {
      _record('diagnostics', 'timeout');
    }
    return '${report}recent (UTC)\n${_events.join('\n')}';
  }

  final String _id;
  bool _cancelled = false;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _record('cancel', 'cancelled');
    unawaited(
      _channel.invokeMethod<void>('cancel', {'id': _id}).catchError((_) {}),
    );
  }

  Future<Object?> _send(String method, Map<String, Object> args) async {
    const cancelled = ProcessingFailure('已取消本机生成');
    if (_cancelled) throw cancelled;
    try {
      final value = await _channel.invokeMethod<Object>(method, {
        'id': _id,
        ...args,
      });
      if (_cancelled) throw cancelled;
      return value;
    } on PlatformException catch (e) {
      if (_cancelled) throw cancelled;
      _record(method, e.code);
      if (e.code == 'context') throw const AppleContextExceeded();
      final status = AppleMinutesStatus.fromCode(e.code);
      if (status != null && status != AppleMinutesStatus.available) {
        _changes.add(null);
        throw ProcessingFailure(status.message);
      }
      throw ProcessingFailure(switch (e.code) {
        'instructions' => '纪要提示词过长，请在纪要设置中缩短后重试。',
        'busy' => '本机模型正忙，请稍后重试。',
        'refused' => '本机模型无法处理这份内容。',
        'cancelled' => cancelled.message,
        _ => '本机生成未完成，请稍后重试。',
      });
    } on MissingPluginException {
      _record(method, 'missingPlugin');
      throw const ProcessingFailure('当前设备无法使用本机模型。');
    }
  }

  Future<({int units, int tokens})> prepare(
    String text,
    List<String> rules,
  ) async {
    final value = await _send('prepare', {'text': text, 'rules': rules});
    if (value case {'units': int units, 'tokens': int tokens}
        when units > 0 && tokens > 0) {
      _record('prepare', 'ok');
      return (units: units, tokens: tokens);
    }
    _record('prepare', 'invalidReply');
    throw const ProcessingFailure('无法获取本机模型的可用容量。');
  }

  Future<String> respond(String instructions, String text, int tokens) async {
    final value = await _send('respond', {
      'instructions': instructions,
      'text': text,
      'tokens': tokens,
    });
    if (value is! String || value.trim().isEmpty) {
      _record('respond', 'invalidReply');
      throw const ProcessingFailure('本机模型没有返回有效正文，请重试。');
    }
    _record('respond', 'ok');
    return value;
  }
}
