import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Store state;
  late String canonical;
  late List<String> calls;
  setUp(() async {
    state = Store()
      ..root = '/data/user/0/net.icxl.app.voiceminutes/files/audio'
      ..db = Vault(
        NativeDatabase.memory(),
        await AesGcm.with256bits().newSecretKey(),
      );
    calls = [];
    messenger.setMockMethodCallHandler(audio, (call) async {
      calls.add(call.method);
      if (call.method == 'start') {
        final dir = call.arguments['dir'] as String;
        canonical = dir.replaceFirst('/data/user/0/', '/data/data/');
      }
      if (call.method == 'status' || call.method == 'stop') {
        return <String, dynamic>{
          'dir': canonical,
          'state': call.method == 'stop' ? 'idle' : 'recording',
          'ms': call.method == 'stop' ? 7100 : 750,
          'level': 0.5,
        };
      }
      return null;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(audio, null);
    await state.db.close();
    state.dispose();
  });

  test(
    'recording survives Android canonical path alias and persists on stop',
    () async {
      await state.start();
      final m = state.meetings.single;
      expect(state.recording, same(m));
      expect(m.ms, 750);
      expect(m.dir, isNot(canonical));
      await state.syncMic({
        'dir': canonical,
        'state': 'paused',
        'ms': 3600,
        'level': 0,
      });
      expect(state.micState, 'paused');
      expect(state.recording, same(m));
      expect(await state.stop(), same(m));
      expect(state.recording, isNull);
      expect(calls, ['start', 'status', 'stop', 'ack']);
      final row = (await state.db.readAll())[m.id]!;
      expect(row['ms'], 7100);
      expect(row['status'], 'local');
    },
  );

  test(
    'notification stop restores saved meeting without starting a new mic',
    () async {
      await state.start();
      final m = state.meetings.single;
      final restored = await state.syncMic({
        'dir': canonical,
        'state': 'idle',
        'ms': 9000,
        'level': 0,
      });
      expect(restored, same(m));
      expect(state.recording, isNull);
      expect(calls, ['start', 'status', 'ack']);
      expect(m.ms, 9000);
      expect(m.status, 'local');
    },
  );
}
