import 'dart:math';

import 'package:flutter/services.dart';

import '../platforms/bridge.dart' show audio;
import 'bailian.dart';

const uploadCodec = 'aac';

/// Compress the upload in memory, before asking for the short-lived policy.
/// The Android encoder persists across reads to avoid gaps and repeated priming.
/// No decrypted cache file, and the encrypted source remains unchanged.
Future<List<Uint8List>> encodeMeeting({
  required int start,
  required int end,
  required Future<Uint8List> Function(int start, int end) read,
  String? vaultDir,
  required void Function() check,
  required Future<void> Function(String label, double fraction) report,
}) async {
  final encoded = <Uint8List>[];
  try {
    await report('正在本机压缩录音 · 0%', 0);
    for (var from = start; from < end; from += 30000) {
      check();
      final to = min(end, from + 30000);
      final args = <String, Object>{'first': from == start, 'last': to == end};
      if (vaultDir != null) {
        // Only AAC crosses the Android bridge. Keep one cancellable call per
        // block so the UI still progresses during a long local encode.
        args.addAll({'dir': vaultDir, 'start': from, 'end': to});
      } else {
        final pcm = await read(from, to);
        check();
        if (pcm.length != (to - from) * 32) {
          throw const ProcessingFailure('无法读取完整录音，请检查原始文件');
        }
        args['pcm'] = pcm;
      }
      final frame = await audio.invokeMethod<Uint8List>(
        vaultDir == null ? 'encodeAac' : 'encodeVaultAac',
        args,
      );
      check();
      if (frame == null || (frame.isEmpty && to - from >= 1000)) {
        throw const ProcessingFailure('本机压缩音频失败，录音已保留');
      }
      if (frame.isNotEmpty) encoded.add(frame);
      final fraction = (to - start) / (end - start);
      await report('正在本机压缩录音 · ${(fraction * 100).floor()}%', fraction);
    }
    return encoded;
  } on PlatformException {
    throw const ProcessingFailure('系统音频编码器无法处理录音，请关闭其他录音应用后重试');
  } finally {
    try {
      await audio.invokeMethod<void>('closeAac');
    } on PlatformException {
      // The final frame also releases the encoder.
    }
  }
}
