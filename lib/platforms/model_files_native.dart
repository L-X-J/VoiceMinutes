import 'dart:typed_data';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path_provider/path_provider.dart';

import '../ai/model_manifest.dart';

Future<String> modelRoot(ModelManifest manifest) async =>
    '${(await getApplicationSupportDirectory()).path}/offline-asr/${manifest.version}';

Future<bool> _verified(String path, int size, String digest) async {
  final file = File(path);
  return await FileSystemEntity.type(path, followLinks: false) ==
          FileSystemEntityType.file &&
      await file.length() == size &&
      (await crypto.sha256.bind(file.openRead()).first).toString() == digest;
}

Future<bool> _checkDirectory(
  String path,
  ModelManifest manifest, [
  SendPort? port,
]) async {
  if (!Directory(path).existsSync()) return false;
  var count = 0;
  for (final entry in manifest.entries) {
    if (!await _verified('$path/${entry.name}', entry.bytes, entry.sha256)) {
      return false;
    }
    count++;
    port?.send((
      state: 'checking',
      file: '',
      fraction: count / manifest.entries.length,
    ));
  }
  return true;
}

Future<bool> modelsReady(String root, ModelManifest manifest) =>
    Isolate.run(() => _checkDirectory('$root/ready', manifest));

int retainedModelBytes(String root, ModelManifest manifest) {
  var total = 0;
  for (final package in manifest.files) {
    final file = File('$root/downloads/${package.id}.tar.bz2');
    if (file.existsSync() && file.lengthSync() == package.bytes) {
      total += package.bytes;
    }
  }
  return total;
}

Future<void> installModels(
  String root,
  ModelManifest manifest,
  void Function(InstallProgress) onProgress,
) async {
  final receive = ReceivePort();
  receive.cast<InstallProgress>().listen(onProgress);
  final port = receive.sendPort;
  try {
    await Isolate.run(() => _install(root, manifest, port));
  } finally {
    receive.close();
  }
}

Future<void> _install(
  String root,
  ModelManifest manifest,
  SendPort port,
) async {
  final ready = Directory('$root/ready');
  final staging = Directory('$root/installing');
  // An interrupted install never publishes a partial directory. Only this
  // version's scratch area is reusable. Other versions may be in use.
  if (staging.existsSync()) staging.deleteSync(recursive: true);
  staging.createSync(recursive: true);
  var extracted = 0;
  try {
    for (final package in manifest.files) {
      final path = '$root/downloads/${package.id}.tar.bz2';
      // Recheck the bytes even if the platform verified them before a restart.
      port.send((state: 'verifying', file: package.id, fraction: 0.0));
      if (!await _verified(path, package.bytes, package.sha256)) {
        if (File(path).existsSync()) File(path).deleteSync();
        throw const FormatException('模型包校验失败，请重新下载');
      }
    }
    for (final package in manifest.files) {
      final path = '$root/downloads/${package.id}.tar.bz2';
      final entries = {for (final entry in package.entries) entry.path: entry};
      final written = <String>{};
      void progress(int bytes) => port.send((
        state: 'extracting',
        file: package.id,
        fraction: (extracted + bytes) / manifest.installedBytes,
      ));
      progress(0);
      final input = InputFileStream(path);
      try {
        TarDecoder().decodeStream(
          BZip2Decoder().decodeLazy(input, verify: true),
          verify: true,
          keepEntries: false,
          callback: (entry) {
            if (entry.isSymbolicLink ||
                entry.isHardLink ||
                entry.name.startsWith('/') ||
                entry.name.contains('\\') ||
                entry.name.split('/').contains('..')) {
              throw const FormatException('模型包包含不安全的路径');
            }
            final expected = entries[entry.name];
            if (expected == null) return;
            if (!entry.isFile ||
                entry.size != expected.bytes ||
                !written.add(expected.name)) {
              throw const FormatException('模型包内容异常');
            }
            // Never construct an output path from a tar header.
            final output = ProgressOutputStream(
              OutputFileStream('${staging.path}/${expected.name}'),
              progress,
              interval: 1 << 20,
            );
            try {
              entry.writeContent(output);
            } finally {
              output.closeSync();
            }
            if (output.written != expected.bytes) {
              throw const FormatException('模型文件不完整');
            }
            extracted += output.written;
          },
        );
      } finally {
        input.closeSync();
      }
      if (written.length != package.entries.length) {
        throw const FormatException('模型包缺少文件');
      }
    }
    port.send((state: 'checking', file: '', fraction: 0.0));
    if (!await _checkDirectory(staging.path, manifest, port)) {
      throw const FormatException('模型文件校验失败，请重新准备');
    }
    if (ready.existsSync()) {
      if (await _checkDirectory(ready.path, manifest)) return;
      // Only a corrupt copy can be removed. The verified archives remain
      // available if the process is interrupted before rename.
      ready.deleteSync(recursive: true);
    }
    staging.renameSync(ready.path);
  } finally {
    if (staging.existsSync()) staging.deleteSync(recursive: true);
  }
}

Future<void> clearModelPackages(String root, ModelManifest manifest) async {
  for (final file in manifest.files) {
    try {
      await File('$root/downloads/${file.id}.tar.bz2').delete();
    } on FileSystemException {
      // A valid installation is usable even if cleanup must wait.
    }
  }
}

Future<String> prepareVad(String root, Uint8List data) async {
  final file = File('$root/silero_vad.onnx');
  await file.parent.create(recursive: true);
  await file.writeAsBytes(data, flush: true);
  return file.path;
}
