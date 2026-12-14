import 'dart:async';
import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'text_endpoint.dart';

const uploadCodec = 'mp3';
const _failure = ProcessingFailure('浏览器无法完成 MP3 压缩，请检查网络后刷新重试；本机录音已保留');

/// Keep one five-second PCM window in flight. The only whole-file buffer
/// accumulated for fetch is compressed (~43 MB for two hours at 48 kbps).
Future<List<Uint8List>> encodeMeeting({
  required int start,
  required int end,
  required Future<Uint8List> Function(int start, int end) read,
  String? vaultDir,
  required void Function() check,
  required Future<void> Function(String label, double fraction) report,
}) async {
  final worker = web.Worker(
    '/vm_encode.js'.toJS,
    web.WorkerOptions(type: 'module'),
  );
  final blocks = <Uint8List>[];
  var failed = false;
  Completer<Uint8List>? pending;
  void fail(web.Event event) {
    failed = true;
    final active = pending;
    if (active != null && !active.isCompleted) active.completeError(_failure);
  }

  worker.onerror = fail.toJS;
  worker.onmessageerror = fail.toJS;
  worker.onmessage = ((web.MessageEvent message) {
    final active = pending;
    if (active != null && !active.isCompleted) {
      active.complete((message.data as JSUint8Array).toDart);
    }
  }).toJS;

  Future<void> encode(Uint8List? pcm) async {
    check();
    if (failed) throw _failure;
    final job = pending = Completer<Uint8List>();
    // Structured clone sends only this window. Never detach shared vault data.
    worker.postMessage(pcm?.toJS);
    final block = await job.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () => throw _failure,
    );
    check();
    if (block.isNotEmpty) blocks.add(block);
  }

  try {
    await report('正在本机压缩 MP3 · 0%', 0);
    for (var from = start; from < end; from += 5000) {
      check();
      final to = min(from + 5000, end);
      final pcm = await read(from, to);
      if (pcm.length != (to - from) * 32) {
        throw const ProcessingFailure('录音片段不完整，已停止上传');
      }
      await encode(pcm);
      final progress = (to - start) / (end - start);
      await report('正在本机压缩 MP3 · ${(progress * 100).floor()}%', progress);
    }
    await encode(null);
    if (blocks.isEmpty) throw _failure;
    return blocks;
  } finally {
    worker.terminate();
  }
}
