import 'dart:typed_data';

import 'package:offline_asr_module/model_directory.dart';
import 'package:offline_asr_module/offline_asr.dart';

import '../platforms/model_files.dart';
import 'minutes.dart' show Json;
import 'model_manifest.dart';
import 'offline_models.dart';
import 'text_endpoint.dart' show ProcessingFailure;

typedef OfflineRecognizer = Future<OfflineAsrResult> Function(
  int durationMs,
  Future<Uint8List> Function(int, int) read,
);

Future<OfflineAsrResult> recognizeLocally(
  int durationMs,
  Future<Uint8List> Function(int, int) read,
) async {
  final manifest = await ModelManifest.load();
  final root = await modelRoot(manifest);
  if (!await modelsReady(root, manifest)) {
    offlineModels.requireRepair();
    throw const ProcessingFailure('离线模型缺失或损坏，请在设置中重新下载');
  }
  return withModelDirectory(
    '$root/ready',
    (directory) => const OfflineAsr().recognizePcm16(
      durationMs: durationMs,
      read: read,
      modelDirectory: directory,
    ),
    profile: OfflineAsrProfile.xAsr,
    speakerModel: OfflineSpeakerModel.nemotron,
  );
}

List<Json> localTurns(OfflineAsrResult result, int durationMs) {
  if ((result.durationSeconds * 1000 - durationMs).abs() > 1) {
    throw const ProcessingFailure('本机转写时长与录音不符，请重试');
  }
  // The meeting editor stores one speaker per turn. Keep mixed speech
  // available for manual review without inventing an extra speaker ID.
  return [
    for (final segment in result.segments)
      if (segment.overlap || (segment.text?.trim().isNotEmpty ?? false))
        {
          'start': (segment.startSeconds * 1000).round(),
          'end': (segment.endSeconds * 1000).round(),
          'text': (segment.text?.trim().isNotEmpty ?? false)
              ? segment.text!
              : '〔重叠发言，待回听〕',
          'speaker': switch (segment.speakerIds) {
            [] => 'unknown',
            [final id] => 'S$id',
            _ => 'overlap',
          },
        },
  ];
}
