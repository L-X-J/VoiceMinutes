import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

const canDownload = false;
const canShare = true;

Future<void> deliverDocument(
  Uint8List data,
  String name,
  String mime,
  Rect origin, {
  required bool share,
}) async {
  final dir = await (await getTemporaryDirectory()).createTemp('vm-export-');
  try {
    final file = File('${dir.path}/$name');
    await file.writeAsBytes(data);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: mime)],
        sharePositionOrigin: origin,
      ),
    );
  } finally {
    // On Android the receiving app reads share_plus's FileProvider copy.
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

Future<void> downloadAudio(String dir, String title) =>
    throw UnsupportedError('本机仅支持导出文档或加密备份');
