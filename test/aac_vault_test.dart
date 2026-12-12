import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/aac.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/pipeline.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vm/audio');
  final bridge =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const dir = '/data/app/files/fake';
  late List<MethodCall> calls;
  Future<Uint8List> noPcm(int _, int _) => fail('Unexpected PCM channel read');

  setUp(() {
    calls = [];
    bridge.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'closeAac') return null;
      return Uint8List.fromList([0xff, 0xf1]);
    });
  });
  tearDown(() => bridge.setMockMethodCallHandler(channel, null));

  test(
    'one hour and a partial block send offsets only, including a legacy cursor',
    () async {
      const start = 4171;
      const end = start + 3600000 + 215;
      final progress = <double>[];
      final aac = await encodeMeeting(
        start: start,
        end: end,
        read: noPcm,
        vaultDir: dir,
        check: () {},
        report: (_, value) async => progress.add(value),
      );
      expect(aac, hasLength(121));
      expect(calls, hasLength(122));
      expect(calls.last.method, 'closeAac');
      for (var i = 0; i < aac.length; i++) {
        final from = start + i * 30000;
        final to = i == 120 ? end : from + 30000;
        expect(calls[i].method, 'encodeVaultAac');
        expect(calls[i].arguments, {
          'dir': dir,
          'start': from,
          'end': to,
          'first': i == 0,
          'last': i == 120,
        });
        expect(progress[i + 1], (to - start) / (end - start));
      }
      expect(progress.first, 0);
      expect(progress.last, 1);
    },
  );

  test('cancellation closes the native session before any upload', () async {
    final client = MockClient((_) async => fail('Unexpected upload'));
    final pipeline = Pipeline(
      key: 'mock',
      asrModel: Bailian.fileModel,
      client: client,
    );
    final meeting = Meeting(id: 'id', title: 'fake', dir: dir, ms: 300000);
    await expectLater(
      pipeline.run(
        meeting,
        read: noPcm,
        save: () async {},
        refresh: () async {
          if (meeting.progress > 0) pipeline.cancel();
        },
        compressLongAudio: true,
        nativeAac: true,
      ),
      throwsA(
        isA<ProcessingFailure>().having(
          (e) => e.message,
          'message',
          contains('停止'),
        ),
      ),
    );
    expect(calls.map((c) => c.method), ['encodeVaultAac', 'closeAac']);
    expect(meeting.checkpoint['cursor'], 0);
    expect(meeting.checkpoint['taskId'], isNull);
  });

  test('resume of a submitted task does not open the native encoder', () async {
    final requests = <String>[];
    final client = MockClient((r) async {
      requests.add(r.url.path);
      return http.Response('{"output":{"task_status":"FAILED"}}', 200);
    });
    final meeting = Meeting(id: 'id', title: 'fake', dir: dir, ms: 3600000)
      ..checkpoint = {'asrModel': Bailian.fileModel, 'taskId': 'original'};
    await expectLater(
      Pipeline(key: 'mock', asrModel: Bailian.fileModel, client: client).run(
        meeting,
        read: noPcm,
        save: () async {},
        compressLongAudio: true,
        nativeAac: true,
      ),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(requests, ['/api/v1/tasks/original']);
    expect(calls, isEmpty);
    expect(meeting.checkpoint['taskId'], 'original');
  });
}
