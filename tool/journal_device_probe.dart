// Exercise the real VAD, encrypted platform codec and ASR on a synthetic
// fixture. Does not request permissions or open a microphone.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:voiceminutes/journal/inference.dart';
import 'package:voiceminutes/platforms/bridge.dart';
import 'package:voiceminutes/platforms/model_files.dart';
import 'package:voiceminutes/store.dart' show newId;

Future<void> checkJournal(String root, Uint8List fixture) async {
  final dir = '${await initializeLibrary()}/audio/${newId()}';
  final vad = await rootBundle.load('assets/offline_asr/silero_vad.onnx');
  final gate = await openGate(
    await prepareVad(root, Uint8List.sublistView(vad)),
  );
  try {
    final start = DateTime.now();
    if (gate.add(Uint8List(32000), start, null).isNotEmpty) {
      throw StateError('VM_VAD_SILENCE');
    }
    final clip = [
      ...gate.add(fixture, start.add(const Duration(seconds: 1)), null),
      ...gate.finish(),
    ].single;
    await audio.invokeMethod('journalSave', {'dir': dir, 'pcm': clip.pcm});
    if (!File('$dir/key.vm').existsSync()) throw StateError('VM_VAULT_KEY');
    final bytes = await audio.invokeMethod<Uint8List>('read', {
      'dir': dir,
      'start': 0,
      'end': clip.pcm.length ~/ 32,
    });
    if (bytes == null || !listEquals(clip.pcm, bytes)) {
      throw StateError('VM_VAULT_READ');
    }
    final decoder = await openDecoder('$root/ready');
    try {
      if ((await decoder.decode(bytes)).isEmpty) {
        throw StateError('VM_JOURNAL_ASR');
      }
    } finally {
      decoder.close();
    }
  } finally {
    gate.close();
    await removeAudio(dir);
  }
}
