import 'dart:typed_data';

import 'package:offline_asr_module/model_directory.dart';
import 'package:offline_asr_module/offline_asr.dart';

import 'minutes.dart' show Json;
import 'text_endpoint.dart' show ProcessingFailure;

typedef OfflineRecognizer = Future<OfflineAsrResult> Function(Uint8List pcm);

Future<OfflineAsrResult> recognizeLocally(Uint8List pcm) async {
  const profile = OfflineAsrProfile.xAsr;
  const speakers = OfflineSpeakerModel.nemotron;
  final samples = Int16List.sublistView(pcm);
  final normalized = Float32List(samples.length);
  for (var i = 0; i < samples.length; i++) {
    normalized[i] = samples[i] / 32768.0;
  }
  return withModelDirectory(
    '',
    (directory) => const OfflineAsr().recognizeSamples(
      normalized,
      modelDirectory: directory,
      profile: profile,
      speakerModel: speakers,
    ),
    profile: profile,
    speakerModel: speakers,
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
      if (segment.text?.trim().isNotEmpty ?? false)
        {
          'start': (segment.startSeconds * 1000).round(),
          'end': (segment.endSeconds * 1000).round(),
          'text': segment.text!,
          'speaker': switch (segment.speakerIds) {
            [] => 'unknown',
            [final id] => 'S$id',
            _ => 'overlap',
          },
        },
  ];
}
