import 'dart:convert';

import 'package:flutter/services.dart';

/// Trusted, shipped with the app. A mirror can supply bytes, never file names
/// or checksums. Each version has its own directory on both platforms.
class ModelManifest {
  ModelManifest.fromJson(Map<String, dynamic> data)
    : version = data['version'],
      files = (data['files'] as List)
          .map((file) => ModelPackage(file))
          .toList() {
    final names = entries.map((e) => e.name).toSet();
    if (!_safeName.hasMatch(version) ||
        files.isEmpty ||
        files.map((f) => f.id).toSet().length != files.length ||
        entries.isEmpty ||
        names.length != entries.length ||
        names.any((name) => !_safeName.hasMatch(name)) ||
        files.any((f) => !_safeName.hasMatch(f.id))) {
      throw const FormatException('无效的离线模型清单');
    }
  }

  static final _safeName = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$');
  static Future<ModelManifest> load() async => ModelManifest.fromJson(
    jsonDecode(await rootBundle.loadString('assets/offline_asr/manifest.json')),
  );

  final String version;
  final List<ModelPackage> files;
  Iterable<ModelEntry> get entries => files.expand((f) => f.entries);
  int get downloadBytes => files.fold(0, (n, f) => n + f.bytes);
  int get installedBytes => entries.fold(0, (n, e) => n + e.bytes);

  Map<String, Object> request() => {
    'version': version,
    'cellular': false,
    'files': [
      for (final file in files)
        {
          'id': file.id,
          'bytes': file.bytes,
          'sha256': file.sha256,
          'primary': file.primary,
          'fallback': file.fallback,
        },
    ],
  };
}

class ModelPackage {
  ModelPackage(Map<String, dynamic> data)
    : id = data['id'],
      bytes = data['bytes'],
      sha256 = data['sha256'],
      primary = data['primary'],
      fallback = data['fallback'],
      entries = [
        for (final entry in data['entries'])
          (
            path: entry['path'] as String,
            name: entry['name'] as String,
            bytes: entry['bytes'] as int,
            sha256: entry['sha256'] as String,
          ),
      ];

  final String id, sha256, primary, fallback;
  final int bytes;
  final List<ModelEntry> entries;
}

typedef ModelEntry = ({String path, String name, int bytes, String sha256});
typedef InstallProgress = ({String state, String file, double fraction});
