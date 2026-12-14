part of 'bailian.dart';

/// One request per mono recording. Never automatically submit a second
/// billable job after a timeout, task failure or expired result.
class _FileTranscription {
  _FileTranscription(this.client, this.host, this.key, this.usage);
  final UsageSession? usage;
  UsageCall? call;
  bool cancelled = false;
  final http.Client client;
  final String host, key;
  static final _id = RegExp(r'^[a-zA-Z0-9_-]{1,160}$');

  Future<List<Map<String, dynamic>>> run({
    required String model,
    List<Uint8List>? aac,
    required int durationMs,
    required Future<Uint8List> Function(int start, int end) read,
    required Future<void> Function(String label, double fraction) report,
    required void Function() check,
    required String? taskId,
    required Future<void> Function(String) onTask,
  }) async {
    if (model != Bailian.fileModel) {
      throw const ProcessingFailure('模型不支持整场异步转写');
    }
    if (durationMs <= 0 || durationMs > 2 * 3600000) {
      throw const ProcessingFailure('整场转写仅支持 2 小时以内的非空录音');
    }
    check();
    late final String id;
    if (taskId == null) {
      final file = await uploadTemporaryAudio(
        client: client,
        host: host,
        key: key,
        model: model,
        aac: aac,
        durationMs: durationMs,
        read: read,
        report: (label, amount) => report(label, .4 * amount.clamp(0, 1)),
        check: check,
      );
      if (!file.startsWith('oss://')) {
        throw const ProcessingFailure('临时上传未返回有效地址');
      }
      await report('提交整场转写任务', .42);
      check();
      call = usage?.start(
        TextEndpoint(model: model),
        UsageStage.asr,
        localDurationMs: durationMs,
      );
      final output = await _api(
        '/api/v1/services/audio/asr/transcription',
        body: {
          'model': model,
          'input': {
            'file_urls': [file],
          },
          'parameters': {'diarization_enabled': true},
        },
      );
      final received = output['task_id'];
      if (received is! String || !_id.hasMatch(received)) {
        throw const ProcessingFailure('未获取转写任务编号，可能已计费，请先核对百炼账单');
      }
      id = received;
      call?.identifyFileTask(id);
      // Persist before cancellation checks, status messages or network polls.
      await onTask(id);
    } else {
      if (!_id.hasMatch(taskId)) {
        throw const ProcessingFailure('转写任务编号无效，已停止查询');
      }
      id = taskId;
      call = usage?.start(
        TextEndpoint(model: model),
        UsageStage.asr,
        localDurationMs: durationMs,
      );
      call?.identifyFileTask(id);
    }

    check();
    await report('查询整场转写进度', .52);
    final watch = Stopwatch()..start();
    for (var n = 0; ; n++) {
      check();
      final output = await _api('/api/v1/tasks/$id');
      check();
      if (output['task_id'] != null && output['task_id'] != id) {
        throw const ProcessingFailure('云端任务编号不匹配，已停止读取');
      }
      final status = output['task_status'];
      if (status == 'SUCCEEDED') {
        // This is the paid operation, even if downloading the result fails.
        await call?.finish(UsageStatus.success);
        final results = output['results'];
        if (results is! List ||
            results.length != 1 ||
            results.first is! Map ||
            results.first['subtask_status'] != 'SUCCEEDED') {
          throw const ProcessingFailure('整场音频转写未成功，请检查录音格式与百炼任务状态');
        }
        final link = results.first['transcription_url'];
        final uri = link is String ? Uri.tryParse(link) : null;
        if (uri == null ||
            uri.scheme != 'https' ||
            uri.userInfo.isNotEmpty ||
            uri.hasFragment ||
            uri.port != 443 ||
            !uri.host.endsWith('.aliyuncs.com')) {
          throw const ProcessingFailure('云端结果下载地址无效，已停止读取');
        }
        await report('下载整场转写结果', .90);
        check();
        // Signed OSS URL only. No DashScope authorization or redirects.
        final req = http.Request('GET', uri)..followRedirects = false;
        final bytes = await _readBytes(req, download: true);
        check();
        await report('整理发言人和时间戳', .97);
        try {
          final rows = bytes.length < 256 * 1024
              ? _fileRows(durationMs, bytes)
              : await processBytes(_fileRows, durationMs, bytes);
          check();
          await report('整场转写已完成', 1);
          return rows;
        } on FormatException {
          throw const ProcessingFailure('转写结果格式不完整，请在结果过期前继续原任务');
        }
      }
      if (status == 'FAILED' || status == 'CANCELED' || status == 'CANCELLED') {
        cancelled = status != 'FAILED';
        throw const ProcessingFailure('整场云端转写失败或已取消，请查看百炼任务记录');
      }
      if (status != 'RUNNING' && status != 'PENDING') {
        throw const ProcessingFailure('无法确认转写任务，可能已过期，请先核对百炼任务记录');
      }
      if (watch.elapsed.inHours >= 1) {
        throw const ProcessingFailure('云端仍在处理，已保存任务编号，可稍后继续查询');
      }
      final seconds = watch.elapsed.inSeconds;
      final label = status == 'PENDING' ? '百炼排队中' : '云端转写并区分发言人';
      // The provider only returns a state, never a percentage or ETA.
      await report(
        '$label · 已等待 ${seconds ~/ 60}分${seconds % 60}秒',
        status == 'PENDING' ? .52 : .60,
      );
      await Future<void>.delayed(Duration(seconds: n < 4 ? 2 : 5));
    }
  }

  Future<Map> _api(String path, {Map? body}) async {
    final req =
        http.Request(body == null ? 'GET' : 'POST', Uri.https(host, path))
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $key';
    if (body != null) {
      req.headers.addAll({
        'Content-Type': 'application/json',
        'X-DashScope-Async': 'enable',
        'X-DashScope-OssResourceResolve': 'enable',
      });
      req.bodyBytes = utf8.encode(jsonEncode(body));
    }
    final bytes = await _readBytes(req);
    try {
      final data = jsonDecode(utf8.decode(bytes));
      _readUsage(req, data);
      if (data case {'output': Map output}) return output;
    } on FormatException {
      // Signed links and raw upstream errors must not leak into the UI.
    }
    throw const ProcessingFailure('百炼任务响应无效，重试前请核对用量');
  }

  void _readUsage(http.Request req, Object? data) {
    if (req.method == 'GET' && data is Map && data['output'] is Map) {
      final id = data['output']['task_id'];
      if (id != null && id != req.url.pathSegments.last) return;
    }
    call?.absorb(data);
  }

  Future<Uint8List> _readBytes(
    http.Request req, {
    bool download = false,
  }) async {
    Future<Uint8List> receive() async {
      final response = await client.send(req);
      if (response.statusCode != 200 && download) {
        await response.stream.listen(null).cancel();
        throw const ProcessingFailure('无法下载结果，链接有效期为 24 小时，请检查网络和任务状态');
      }
      final limit = download ? 64 * 1024 * 1024 : 1024 * 1024;
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (buffer.length + chunk.length > limit) {
          throw const ProcessingFailure('结果文件过大，已停止读取');
        }
        buffer.add(chunk);
      }
      if (response.statusCode != 200) {
        try {
          _readUsage(req, jsonDecode(utf8.decode(buffer.takeBytes())));
        } on FormatException {
          // Preserve the sanitized HTTP error for text-only error pages.
        }
        final message = switch (response.statusCode) {
          401 || 403 => '请检查北京地域密钥、模型权限和账户余额',
          404 => '请检查业务空间、模型名称和任务有效期',
          429 => '已达到调用限额，请稍后再试',
          _ => '百炼未接受请求，请先核对用量',
        };
        throw ProcessingFailure('整场转写 · $message（${response.statusCode}）');
      }
      return buffer.takeBytes();
    }

    try {
      return await receive().timeout(Duration(seconds: download ? 120 : 45));
    } on ProcessingFailure {
      rethrow;
    } on Exception {
      throw ProcessingFailure(
        req.method == 'POST'
            ? '提交结果未确认，可能已计费，请先核对百炼任务记录'
            : '云端连接中断，已保存任务编号，可稍后继续查询',
      );
    }
  }
}

List<Map<String, dynamic>> _fileRows(int duration, Uint8List bytes) {
  final result = jsonDecode(utf8.decode(bytes));
  // We upload a single mono track. Reject unexpected channels rather than
  // flattening unrelated speaker IDs onto the same timeline.
  if (result case {'transcripts': [Map channel]}) {
    if (channel['channel_id'] != null && channel['channel_id'] != 0) {
      throw const FormatException();
    }
    return _nativeTurns({'output': channel}, duration);
  }
  throw const FormatException();
}
