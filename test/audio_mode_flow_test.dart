import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Records extends Fake implements Vault {
  Map<String, String> rows = {};
  bool fail = false;
  @override
  Future<void> replace(Map<String, String> records) async {
    if (fail) throw StateError('disk full');
    rows = records;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Store local;
  late Directory root;
  late _Records db;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('vm_modes');
    db = _Records();
    local = Store()
      ..root = root.path
      ..db = db;
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(audio, null);
    local.dispose();
    await root.delete(recursive: true);
  });

  test(
    'legacy audio stays encrypted and a failed preference change rolls back',
    () async {
      final old = Meeting(id: 'old', title: 'old', dir: 'old').toJson()
        ..remove('audioEncrypted');
      expect(Meeting.fromJson(old, root.path).audioEncrypted, true);
      db.fail = true;
      await expectLater(local.setAudioEncryption(false), throwsStateError);
      expect(local.encryptAudio, true);
      expect(local.changingEncryption, false);
    },
  );
  test(
    'new record snapshots selection, including notification stop and restart',
    () async {
      late String dir;
      await local.setAudioEncryption(false);
      messenger.setMockMethodCallHandler(audio, (call) async {
        if (call.method == 'start') {
          expect(call.arguments['encrypted'], false);
          dir = call.arguments['dir'];
        }
        if (call.method == 'status' || call.method == 'stop') {
          return {
            'state': call.method == 'stop' ? 'idle' : 'recording',
            'dir': dir,
            'ms': 2001,
            'level': 0,
          };
        }
        return null;
      });
      await local.start();
      expect(local.recording!.audioEncrypted, false);
      await local.setAudioEncryption(true);
      final m = await local.stop();
      expect(m!.audioEncrypted, false);
      final restored = Meeting.fromJson(jsonDecode(db.rows[m.id]!), root.path);
      expect(restored.audioEncrypted, false);
      expect(jsonDecode(db.rows['_settings']!)['encryptAudio'], true);
    },
  );
  test('one-time share override is independent of encrypted default; cleanup after failure', () async {
    String path = '';
    var reject = false;
    messenger.setMockMethodCallHandler(audio, (call) async {
      if (call.method == 'importStatus') return null;
      expect(call.method, reject ? 'pick' : 'importShare');
      expect(call.arguments['encrypted'], reject);
      path = call.arguments['dir'];
      await Directory(path).create(recursive: true);
      await File('$path/marker').writeAsString('demo');
      if (reject) throw StateError('failed');
      return {'ms': 32000, 'name': 'example.wav'};
    });
    final m = (await local.import(shared: true, encrypted: false))!;
    expect(m.audioEncrypted, false);
    expect(File('${m.dir}/marker').existsSync(), true);
    expect(Directory(path).existsSync(), false);
    expect(local.encryptAudio, true);
    reject = true;
    await expectLater(local.import(), throwsA(anything));
    expect(Directory(path).existsSync(), false);
    expect(local.meetings.single, m);
  });
  test(
    'encrypted backup restore never follows a plaintext default or stale mode',
    () async {
      await local.setAudioEncryption(false);
      final m = Meeting(
        id: 'restored',
        title: 'restored',
        dir: 'local',
        audioEncrypted: false,
      );
      messenger.setMockMethodCallHandler(audio, (call) async {
        expect(call.method, 'restore');
        final dir = Directory("${call.arguments['root']}/restored");
        await dir.create(recursive: true);
        return jsonEncode({
          'version': 1,
          'meetings': [m.toJson()],
        });
      });
      expect(await local.backup('mock-pass-1234', restore: true), true);
      expect(local.meetings.single.audioEncrypted, true);
      expect(local.encryptAudio, false);
      expect(jsonDecode(db.rows['restored']!)['audioEncrypted'], true);
    },
  );
  test(
    'failed backup restore rolls back only newly published audio and can retry',
    () async {
      final existing = Directory('${root.path}/existing');
      await existing.create();
      await File('${existing.path}/marker').writeAsString('original');
      messenger.setMockMethodCallHandler(audio, (call) async {
        final entries = <Map<String, dynamic>>[];
        for (final id in ['new1', 'existing', 'new2']) {
          final dir = Directory("${call.arguments['root']}/$id");
          await dir.create(recursive: true);
          await File('${dir.path}/marker').writeAsString('imported');
          entries.add(Meeting(id: id, title: id, dir: id).toJson());
        }
        return jsonEncode({'version': 1, 'meetings': entries});
      });
      db.fail = true;
      await expectLater(
        local.backup('mock-pass-1234', restore: true),
        throwsStateError,
      );
      expect(local.meetings, isEmpty);
      expect(root.listSync().map((e) => e.path), [existing.path]);
      db.fail = false;
      expect(await local.backup('mock-pass-1234', restore: true), true);
      expect(
        local.meetings.map((m) => m.id),
        unorderedEquals(['new1', 'new2']),
      );
      expect(await File('${existing.path}/marker').readAsString(), 'original');
      for (final m in local.meetings) {
        expect(await File('${m.dir}/marker').readAsString(), 'imported');
      }
    },
  );
}
