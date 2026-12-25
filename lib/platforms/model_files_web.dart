import 'dart:typed_data';

import '../ai/model_manifest.dart';

Future<String> modelRoot(ModelManifest manifest) async =>
    throw UnsupportedError('仅限移动设备');
Future<bool> modelsReady(String root, ModelManifest manifest) async => false;
int retainedModelBytes(String root, ModelManifest manifest) => 0;
Future<void> installModels(
  String root,
  ModelManifest manifest,
  void Function(InstallProgress) onProgress,
) async => throw UnsupportedError('仅限移动设备');
Future<void> clearModelPackages(String root, ModelManifest manifest) async {}
Future<String> prepareVad(String root, Uint8List data) async =>
    throw UnsupportedError("仅限手机");
