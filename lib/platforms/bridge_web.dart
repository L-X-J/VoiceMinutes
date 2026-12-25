import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

const isBrowser = true;
const isAndroid = false;
const isIOS = false;
const supportsAudio = true;
const audio = BrowserAudio();
void setJournalOpenHandler(void Function()? onOpen) {}
Stream<void> get fileDrops =>
    const web.EventStreamProvider<web.Event>('vm-drop')
        .forTarget(web.window)
        .map((_) {});

@JS('vmAudio.call')
external JSPromise<JSAny?> _audio(JSString action, JSAny? args);
@JS('vmFiles.call')
external JSPromise<JSAny?> _file(JSString action, JSAny? args);
@JS('vmAudio.remove')
external JSPromise<JSAny?> _remove(JSString dir);
@JS('vmDB.exists')
external JSPromise<JSBoolean> _exists(JSString dir);

/// Same contract as the Kotlin and Swift endpoints. Only values from local
/// adapters enter this boundary. Never propagate native JS stacks or payloads.
class BrowserAudio {
  const BrowserAudio();

  Future<T?> invokeMethod<T>(String method, [Object? args]) async {
    if (method == 'appVersion') return null;
    final files = const {'backup', 'restore', 'finishRestore'}.contains(method);
    try {
      final action = method.toJS;
      final payload = args.jsify();
      final result =
          await (files ? _file(action, payload) : _audio(action, payload))
              .toDart;
      // Wasm dartifies every JS Number as double. Keep the same integer
      // millisecond contract used by StandardMessageCodec on mobile.
      final value = result.dartify();
      if (method == 'recover' && value is num) return value.toInt() as T;
      if (value is Map && value['ms'] is num) {
        value['ms'] = (value['ms'] as num).toInt();
      }
      return value as T?;
    } catch (error) {
      final text = error.toString().replaceFirst(RegExp(r'^\w*Error: '), '');
      throw PlatformException(
        code: 'browser',
        message: storageFailure(error)
            ? '浏览器存储空间不足，请先备份并腾出空间'
            : RegExp(r'^[\u4e00-\u9fff]').hasMatch(text) && text.length < 180
            ? text
            : '操作未完成，请检查浏览器权限、录音格式和本地存储',
      );
    }
  }

  Future<Map<K, V>?> invokeMapMethod<K, V>(
    String method, [
    Object? args,
  ]) async => (await invokeMethod<Map>(method, args))?.cast<K, V>();
}

bool storageFailure(Object error) => error.toString().contains('QuotaExceeded');
Future<String> initializeLibrary() async {
  // A few Material labels explicitly request Roboto, bypassing the active
  // theme. Register the bundled CJK font as a local fallback for those runs.
  final font = FontLoader('Roboto')
    ..addFont(rootBundle.load('assets/fonts/NotoSansSC-Regular.ttf'));
  await font.load();
  return 'browser';
}

Future<bool> hasClip(String path) async => false;

Future<void> removeAudio(String path) async {
  await _remove(path.toJS).toDart;
}

Future<void> discardPending(String path) => removeAudio(path);

// The immutable meeting id is also the chunk key. Publishing metadata
// through Vault.replace makes a completed import visible without copying it.
Future<void> commitImport(String pending, String path) async {}
Future<bool> restoreAudio(String staged, String path) async {
  if (!(await _exists(path.toJS).toDart).toDart) {
    throw const FormatException('备份不完整');
  }
  return true;
}

Future<void> finishRestore(
  String staging,
  bool saved,
  Iterable<String> published,
) => audio.invokeMethod<void>('finishRestore', {'commit': saved});

void confirmLibraryReady(String root) {}
