import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'on-disk v1 encrypted rows survive missing keys, upgrade and reopen',
    () async {
      final root = await Directory.systemTemp.createTemp('vm-upgrade-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/v1.db');
      final cipher = AesGcm.with256bits();
      final key = await cipher.newSecretKey();
      final old = Meeting(id: 'old1', title: 'fixture', dir: 'audio/old1')
        ..names = {'S1': '发言人甲'}
        ..checkpoint = {'taskId': 'synthetic'};
      final row = old.toJson()
        ..['minutes'] = {'summary': 'first'}
        ..remove('markdown')
        ..remove('minuteMode')
        ..remove('notes');
      // Reproduce the pre-upgrade database with a separate SQLite writer.
      final db = sqlite3.open(file.path);
      try {
        db.execute('PRAGMA user_version = 1');
        db.execute(
          'CREATE TABLE vault (id TEXT PRIMARY KEY, body BLOB NOT NULL)',
        );
        for (final entry in {
          'old1': row,
          '_settings': {'theme': 'dark'},
        }.entries) {
          final box = await cipher.encrypt(
            utf8.encode(jsonEncode(entry.value)),
            secretKey: key,
            aad: utf8.encode(entry.key),
          );
          db.execute('INSERT INTO vault VALUES (?,?)', [
            entry.key,
            Uint8List.fromList(box.concatenation()),
          ]);
        }
      } finally {
        db.close();
      }

      FlutterSecureStorage.setMockInitialValues({});
      final before = await file.readAsBytes();
      await expectLater(Vault.open(root.path), throwsStateError);
      expect(await file.readAsBytes(), orderedEquals(before));
      expect(await Vault.secure.readAll(), isEmpty);

      FlutterSecureStorage.setMockInitialValues({
        'storage_v1': base64Encode(await key.extractBytes()),
      });
      final upgraded = await Vault.open(root.path);
      try {
        final rows = await upgraded.readAll();
        final meeting = Meeting.fromJson(rows['old1'], '${root.path}/audio');
        expect(meeting.display('S1'), '发言人甲');
        expect(meeting.markdownRevisions, isEmpty);
        expect(meeting.notes, isEmpty);
        expect(meeting.checkpoint['taskId'], 'synthetic');
        meeting.applyMarkdown('second');
        await upgraded.replace({
          '_settings': jsonEncode(rows['_settings']),
          'old1': jsonEncode(meeting.toJson()),
        });
      } finally {
        await upgraded.close();
      }
      final reopened = await Vault.open(root.path);
      addTearDown(reopened.close);
      final rows = await reopened.readAll();
      expect(rows['_settings']['theme'], 'dark');
      expect(rows['old1']['markdown'], 'second');
      expect(
        rows['old1']['markdownRevisions'].single['markdown'],
        contains('first'),
      );
      expect(
        latin1.decode(await file.readAsBytes()),
        isNot(contains('fixture')),
      );
    },
  );
}
