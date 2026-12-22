import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_asr_module/offline_asr.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/pipeline.dart';

void main() {
  Meeting recording() =>
      Meeting(id: 'local', title: 'Test', dir: '', ms: 61000);

  OfflineAsrResult result() => OfflineAsrResult(
    durationSeconds: 61,
    speakerModel: OfflineSpeakerModel.nemotron,
    segments: [
      for (final (i, ids) in [
        [4],
        [4, 6],
        <int>[],
        [6],
        [4],
      ].indexed)
        OfflineAsrSegment(
          startSeconds: i.toDouble(),
          endSeconds: i + 1.0,
          speakerIds: ids,
          text: '第$i段',
          overlap: ids.length > 1,
        ),
    ],
  );

  test(
    'offline reads every PCM block and stops before any text request',
    () async {
      final m = recording();
      final ranges = <(int, int)>[];
      await Pipeline.offline(
        recognize: (bytes) async {
          expect(bytes.length, m.ms * 32);
          expect(bytes.first, 1);
          expect(bytes.last, 2);
          return result();
        },
      ).run(
        m,
        read: (start, end) async {
          ranges.add((start, end));
          return Uint8List((end - start) * 32)
            ..first = 1
            ..last = 2;
        },
        save: () async {},
      );
      expect(ranges, [(0, 60000), (60000, 61000)]);
      expect(m.segments.map((s) => s.speaker), [
        'S1',
        'overlap',
        'unknown',
        'S2',
        'S1',
      ]);
      expect(m.segments[1].overlap, isTrue);
      expect(m.segments[2].raw, '第2段');
      expect(m.segments.last.start, 4000);
      expect(m.transcriptionComplete, isTrue);
      expect(m.usage, isEmpty);
      expect(m.minutes, isEmpty);
      expect(m.checkpoint.containsKey('taskId'), isFalse);
      expect(
        Pipeline.modelsChanged(m, Bailian.fileModel, Bailian.textModel),
        isFalse,
      );
    },
  );

  test(
    'offline never replaces a pending Filetrans task or a complete transcript',
    () async {
      for (final checkpoint in [
        {'taskId': 'saved'},
        {'asrDone': true},
      ]) {
        final m = recording()..checkpoint = {...checkpoint};
        await expectLater(
          Pipeline.offline().run(
            m,
            read: (_, _) => fail('Unexpected read'),
            save: () async {},
          ),
          throwsA(isA<ProcessingFailure>()),
        );
        expect(m.checkpoint, checkpoint);
      }
    },
  );

  test('discard a late offline response after cancellation', () async {
    final m = recording();
    late Pipeline pipeline;
    pipeline = Pipeline.offline(
      recognize: (_) async {
        pipeline.cancel();
        return result();
      },
    );
    await expectLater(
      pipeline.run(
        m,
        read: (a, b) async => Uint8List((b - a) * 32),
        save: () async {},
      ),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(m.segments, isEmpty);
    expect(m.transcriptionComplete, isFalse);
  });
}
