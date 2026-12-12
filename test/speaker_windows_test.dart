import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/ai/speaker_windows.dart';
import 'package:voiceminutes/models.dart';

Map<String, dynamic> line(int a, int b, String id, String text) => {
  'start': a,
  'end': b,
  'speaker': id,
  'text': text,
};

void main() {
  test(
    'one hour, one identity map with gaps, overlap and concurrent starts',
    () {
      final out = speakerTurns(
        previous: [],
        origin: 0,
        limit: 3600000,
        turns: [
          line(0, 1200, 'alice', '早上好'),
          line(10000, 13000, 'bob', '我们开始'),
          line(3000000, 3001400, 'alice', '没问题'),
          line(3000000, 3001000, 'bob', '好'),
          line(3500000, 3500800, 'unknown', '听不到'),
          line(3599880, 3600010, 'alice', '再见'),
        ],
      );
      expect(out.map((s) => s.speaker), [
        'S1',
        'S2',
        'S1',
        'S2',
        'unknown',
        'S1',
      ]);
      expect(out.map((s) => s.id).toSet(), hasLength(6));
      expect(out[2].overlap && out[3].overlap, isTrue);
      expect(out.last.end, 3600000);
    },
  );
  test('resuming legacy job does not assign new turns to legacy people', () {
    final out = speakerTurns(
      previous: [Segment(id: 't0', speaker: 'S1', start: 0, end: 2000)],
      origin: 2000,
      limit: 8500,
      turns: [line(0, 800, 'S1', '是的')],
    );
    expect(out.single.speaker, 'S2');
    expect(out.single.start, 2000);
  });
}
