import 'dart:async';

import 'package:flutter/services.dart';

/// One foreground-initiated run. Never pass meeting titles, audio, model
/// responses, or platform errors to the lock screen.
class IosProcessing {
  IosProcessing(this._id);

  static const _channel = MethodChannel('vm/processing');
  final String _id;
  String? _mode;
  bool _expired = false;
  final _streamClock = Stopwatch();
  (String, int)? _last;

  bool get continued => _mode == 'continued';

  String get hint => switch (_mode) {
    'continued' => '可以切换应用或锁屏，在锁屏或灵动岛查看进度。请勿强制退出声笺。',
    'limited' => '本次只能短时在后台处理。若系统暂停，请回到声笺继续。',
    'foreground' => '系统未允许后台处理，请保持应用在前台。',
    _ => '正在申请后台处理时间…',
  };

  Future<T?> _send<T>(String method, Map<String, Object> data) async {
    try {
      return await _channel.invokeMethod<T>(method, {'id': _id, ...data});
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> start({
    required bool offline,
    required bool textOnly,
    required bool review,
    required void Function() onExpired,
  }) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'expired' && call.arguments == _id && !_expired) {
        _expired = true;
        onExpired();
      }
    });
    final title = offline
        ? '离线转写'
        : textOnly
        ? '生成纪要'
        : review
        ? '语音转写'
        : '转写与纪要';
    _mode =
        await _send<String>('start', {'title': '声笺 · $title'}) ?? 'foreground';
  }

  Future<void> update(String stage, double progress) async {
    if (_expired || progress >= 1) return;
    // Show one overall percentage, not two different upload and job values.
    if (stage.startsWith('上传录音至百炼临时存储 · ')) stage = '上传录音至百炼临时存储';
    final percent = (progress * 100).floor().clamp(0, 99);
    if (_last == (stage, percent)) return;
    _last = (stage, percent);
    await _send<void>('update', {'stage': stage, 'percent': percent});
  }

  // A streaming response has a real character count but no known total.
  void streaming(int length, double progress) {
    if (_streamClock.isRunning && _streamClock.elapsed.inSeconds < 2) return;
    _streamClock
      ..reset()
      ..start();
    unawaited(update('正在生成纪要 · 已接收 $length 字符', progress));
  }

  Future<void> finish({required bool success, required bool review}) async {
    _channel.setMethodCallHandler(null);
    await _send<void>('end', {
      'success': success,
      'stage': success ? (review ? '转写已完成，请核对发言人' : '纪要已生成') : '处理未完成，请打开声笺查看',
    });
  }
}
