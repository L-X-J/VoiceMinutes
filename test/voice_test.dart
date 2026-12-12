import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/voice.dart';

List<double> axis(int n, [double scale = 1]) =>
    List.generate(192, (i) => i == n ? scale : 0);

void main() {
  final a = axis(0), b = axis(1);
  test('profiles reject strangers, corrupted samples and ambiguous names', () {
    final profiles = {
      'A': [a],
      'B': [b],
    };
    expect(VoiceEngine.match(axis(0, 15), profiles), 'A');
    expect(VoiceEngine.match(axis(4), profiles), isNull);
    expect(VoiceEngine.match([...a, 0], profiles), isNull);
    expect(VoiceEngine.match(axis(0, double.nan), profiles), isNull);
    expect(VoiceEngine.match(axis(0, 0), profiles), isNull);
    expect(
      VoiceEngine.match(a, {
        'A': [a, b],
      }),
      isNull,
    );
    expect(
      VoiceEngine.match(a, {
        'A': [a, a, b],
      }),
      'A',
    );
    expect(
      VoiceEngine.match(a, {
        ...profiles,
        'C': [a],
      }),
      isNull,
    );
  });

  test('overlapping regions are returned once and retain clipped times', () {
    expect(
      voiceTimeline([
        (start: -10, end: 2000, speaker: 0),
        (start: 1700, end: 3100, speaker: 1),
        (start: 3300, end: 9000, speaker: 1),
      ], 4500),
      [
        (start: 0, end: 1700, speaker: 0),
        (start: 1700, end: 2000, speaker: -1),
        (start: 2000, end: 4500, speaker: 1),
      ],
    );
  });

  test('window-local label permutations preserve speaker identity', () {
    final centers = <String, List<double>>{};
    final first = VoiceEngine.reconcile([
      VoiceSpan(0, 2300, 'A', a, false),
      VoiceSpan(2300, 5900, 'B', b, false),
    ], centers);
    expect(first.map((s) => s.speaker), ['S1', 'S2']);
    final later = VoiceEngine.reconcile([
      VoiceSpan(0, 3400, 'A', b, false),
      VoiceSpan(3400, 4000, 'O', a, true),
      VoiceSpan(4000, 9000, 'B', a, false),
      VoiceSpan(9000, 10500, 'C', a, false),
    ], centers);
    expect(later.map((s) => s.speaker), ['S2', 'overlap', 'S1', 'S3']);
    expect(later[1].vector, isEmpty);
  });

  test(
    'tiny/silent windows do not cause shared identities or enrollment',
    () async {
      final engine = VoiceEngine.forTest('assets/models');
      final centers = <String, List<double>>{};
      expect(await engine.analyze(Uint8List(3200), centers), isEmpty);
      final sample = Uint8List(3200)..[0] = 42;
      expect((await engine.analyze(sample, centers)).single.speaker, 'S1');
      expect((await engine.analyze(sample, centers)).single.speaker, 'S2');
      expect(await engine.embed(sample), isEmpty);
      await expectLater(
        engine.analyze(Uint8List(1), centers),
        throwsArgumentError,
      );
      await expectLater(
        engine.analyze(Uint8List(63000 * 32), centers),
        throwsArgumentError,
      );
      await engine.dispose();
      await expectLater(engine.analyze(sample, centers), throwsStateError);
    },
  );

  test('packaged weights match pinned SHA-256 hashes', () async {
    for (final entry in {
      'cam.onnx':
          'e6af4d4c444f3dab01d991bb9b7d5af98eb979e329f6c8880a19d5553561ed25',
      'segmentation.onnx':
          '220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079',
    }.entries) {
      final hash = await sha256
          .bind(File('assets/models/${entry.key}').openRead())
          .first;
      expect(hash.toString(), entry.value);
    }
  });

  // Optional integration check with public test clips. No human recordings are
  // bundled in the repository. Inputs: mono PCM16LE at 16 kHz.
  final dir = Platform.environment['VM_VOICE_FIXTURES'];
  if (dir != null) {
    test(
      'real native model inference, cross-window reconciliation and matching',
      () async {
        final engine = VoiceEngine.forTest(
          'assets/models',
          Platform.environment['VM_SHERPA_LIB'],
        );
        final centers = <String, List<double>>{};
        Uint8List pcm(String id) => File('$dir/$id.pcm').readAsBytesSync();
        final wav = pcm('four');
        final turns = await engine.analyze(wav, centers);
        expect(
          turns.where((s) => !s.overlap).map((s) => s.speaker).toSet().length,
          4,
        );
        expect(turns.any((t) => t.vector.length == 192), isTrue);
        for (int i = 1; i < turns.length; ++i) {
          expect(turns[i - 1].end, lessThanOrEqualTo(turns[i].start));
        }
        final duplicate = await engine.analyze(wav, centers);
        for (int i = 0; i < turns.length; ++i) {
          if (turns[i].vector.isNotEmpty) {
            expect(duplicate[i].speaker, turns[i].speaker);
          }
        }
        final profiles = {
          'A': [await engine.embed(pcm('a'))],
          'B': [await engine.embed(pcm('b'))],
        };
        expect(VoiceEngine.match(await engine.embed(pcm('a2')), profiles), 'A');
        expect(VoiceEngine.match(await engine.embed(pcm('b2')), profiles), 'B');
        final short = await engine.analyze(pcm('a').sublist(0, 32000), {});
        expect(short, isNotEmpty);
        await engine.dispose();
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}
