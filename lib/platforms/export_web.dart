import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui' show Rect;

const canDownload = true;

@JS('vmFiles.canShare')
external bool get canShare;

@JS('vmFiles.document')
external JSPromise<JSAny?> _deliver(
  JSUint8Array data,
  String name,
  String mime,
  bool share,
);

@JS('vmFiles.audio')
external JSPromise<JSAny?> _audio(String dir, String title);

Future<void> deliverDocument(
  Uint8List data,
  String name,
  String mime,
  Rect origin, {
  required bool share,
}) async {
  await _deliver(data.toJS, name, mime, share).toDart;
}

Future<void> downloadAudio(String dir, String title) async {
  await _audio(dir, title).toDart;
}
