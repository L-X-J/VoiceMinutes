// Only used by the iOS simulator workflow. Verify both native runtimes
// before the existing library-ready signal, without writing any transcript.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:voiceminutes/ai/model_manifest.dart';
import 'package:voiceminutes/main.dart' as app;
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/pipeline.dart';
import 'package:voiceminutes/platforms/model_files.dart';

import 'journal_device_probe.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final manifest = await ModelManifest.load();
  final root = await modelRoot(manifest);
  if (retainedModelBytes(root, manifest) == manifest.downloadBytes) {
    await installModels(root, manifest, (_) {});
    await clearModelPackages(root, manifest);
  }
  // The bundled probe is a canonical 16 kHz mono PCM16 WAV.
  final wav = await rootBundle.load('assets/probe.wav');
  final pcm = Uint8List.sublistView(wav, 44);
  final meeting = Meeting(
    id: 'offline-probe',
    title: 'Offline probe',
    dir: '',
    ms: pcm.length ~/ 32,
  );
  await Pipeline.offline().run(
    meeting,
    read: (start, end) async =>
        Uint8List.sublistView(pcm, start * 32, end * 32),
    save: () async {},
  );
  if (!meeting.transcriptionComplete ||
      meeting.usage.isNotEmpty ||
      !meeting.segments.any(
        (s) => s.speaker.startsWith('S') && s.text.isNotEmpty,
      )) {
    throw StateError('VM_OFFLINE_PROBE_FAILED');
  }
  await checkJournal(root, pcm);
  app.main();
}
