// Entry point for web_ai_test.py. The runner intercepts every HTTP request.
import 'dart:typed_data';

import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/ai/mp3_web.dart';
import 'package:voiceminutes/ai/workflow.dart';
import 'package:web/web.dart' as web;

Future<void> main() async {
  if (web.window.location.host != 'localhost:8761' ||
      web.document.title != 'vm-mock') {
    throw StateError('Use tool/web_ai_test.py');
  }
  final ms = web.window.location.search == '?long' ? 7200000 : 300000;
  final tone = Int16List.fromList([
    for (var i = 0; i < 80000; i++) (i % 40 - 20) * 400,
  ]);
  var reads = 0;
  final blocks = await encodeMeeting(
    start: 0,
    end: ms,
    read: (a, b) async {
      if (b - a > 5000) throw StateError('PCM window too large');
      reads++;
      return Uint8List.view(tone.buffer, 0, (b - a) * 32);
    },
    report: (_, _) async {},
    check: () {},
  );
  if (reads != ms ~/ 5000) throw StateError('incomplete audio');
  final service = Bailian('mock', '', asrModel: Bailian.fileModel);
  String? id;
  Future<void> process() async {
    final rows = await service.fileTranscribe(
      model: Bailian.fileModel,
      aac: blocks,
      durationMs: ms,
      read: (_, _) => throw StateError('re-read'),
      report: (_, _) async {},
      check: () {},
      taskId: id,
      onTask: (value) async {
        if (id != null) throw StateError('duplicate job');
        id = value;
      },
    );
    if (id != 'example' || rows.single['text'] != 'sample') {
      throw StateError('invalid result');
    }
  }

  await process();
  await process();
  service.close();
  final custom = Bailian(
    '',
    '',
    textKey: 'mock',
    textEndpoint: const TextEndpoint(
      model: 'mock',
      provider: TextProvider.custom,
      baseUrl: 'https://text.example.invalid/v1',
    ),
  );
  var proof = false, branches = 0;
  Future<void> extract() async {
    if (!proof) throw StateError('invalid stage order');
    await custom.probeText();
    branches++;
  }

  await runWorkflow(
    proofread: () async => proof = true,
    decisions: extract,
    actions: extract,
    verify: () async {
      if (branches != 2) throw StateError('incomplete join');
    },
  );
  custom.close();
  web.document.title = 'passed';
}
