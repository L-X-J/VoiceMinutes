// Only used by the iOS simulator workflow. Verify both native runtimes
// before the existing library-ready signal, without writing any transcript.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:voiceminutes/main.dart' as app;
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/pipeline.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
  app.main();
}
