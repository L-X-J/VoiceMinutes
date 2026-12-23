import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Only random row ids and authenticated ciphertext reach SQLite and its journals.
class Vault extends GeneratedDatabase {
  Vault(super.executor, this._key);
  final SecretKey _key;
  final _cipher = AesGcm.with256bits();
  static const secure = FlutterSecureStorage();
  @override
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo> get allTables => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) => customStatement(
      'CREATE TABLE vault (id TEXT PRIMARY KEY, body BLOB NOT NULL)',
    ),
  );
  static Future<Vault> open(String root) async {
    var key = await secure.read(key: 'storage_v1');
    if (key == null) {
      if (await File('$root/v1.db').exists()) {
        throw StateError('无法取得数据密钥，请勿清除应用数据');
      }
      key = base64Encode(
        await (await AesGcm.with256bits().newSecretKey()).extractBytes(),
      );
      await secure.write(key: 'storage_v1', value: key);
    }
    return Vault(
      NativeDatabase.createInBackground(File('$root/v1.db')),
      SecretKey(base64Decode(key)),
    );
  }

  // Starter meetings are only created in the browser.
  Future<bool> matchesDemoAudio(String id) async => false;

  final _last = <String, String>{};
  Future<Map<String, dynamic>> readAll() async {
    final out = <String, dynamic>{};
    for (final row in await customSelect('SELECT * FROM vault').get()) {
      final id = row.read<String>('id');
      final box = SecretBox.fromConcatenation(
        row.read<Uint8List>('body'),
        nonceLength: 12,
        macLength: 16,
      );
      final plain = utf8.decode(
        await _cipher.decrypt(box, secretKey: _key, aad: utf8.encode(id)),
      );
      out[id] = jsonDecode(plain);
      _last[id] = plain;
    }
    return out;
  }

  Future<void> replace(Map<String, String> records) => patch(
    records,
    _last.keys.where((id) => !records.containsKey(id)).toList(),
  );

  // Caller serializes patches with full library replacements. Completed
  // utterances should not re-encode a whole day's earlier conversations.
  Future<void> patch(Map<String, String> records, List<String> removed) async {
    final changed = <String, Uint8List>{};
    for (final e in records.entries) {
      if (_last[e.key] == e.value) continue;
      final box = await _cipher.encrypt(
        utf8.encode(e.value),
        secretKey: _key,
        aad: utf8.encode(e.key),
      );
      changed[e.key] = box.concatenation();
    }
    await transaction(() async {
      for (final id in removed) {
        await customStatement('DELETE FROM vault WHERE id=?', [id]);
      }
      for (final e in changed.entries) {
        await customStatement('INSERT OR REPLACE INTO vault VALUES (?,?)', [
          e.key,
          e.value,
        ]);
      }
    });
    for (final id in removed) {
      _last.remove(id);
    }
    _last.addAll(records);
  }
}
