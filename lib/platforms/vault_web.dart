import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/services.dart';

import 'demo_library.dart';
import 'legacy_web.dart';

@JS('vmDB.openLibrary')
external JSPromise<JSAny?> _open();
@JS('vmDB.readAll')
external JSPromise<JSString> _readAll();
@JS('vmDB.replace')
external JSPromise<JSAny?> _replace(JSString payload);
@JS('vmDB.legacyRows')
external JSPromise<JSString?> _legacyRows(JSBoolean withOrigin);
@JS('vmDB.matchesSample')
external JSPromise<JSBoolean> _matchesSample(JSString id, JSString digest);
@JS('vmDB.migrateAudio')
external JSPromise<JSBoolean> _migrateAudio(
  JSString id,
  JSString name,
  JSNumber ms,
  JSBoolean sample,
);

/// Web credentials live only in this page. No key is written to IndexedDB,
/// localStorage, sessionStorage, backups, or URLs.
class _SessionSecrets {
  final _secrets = <String, String>{};
  Future<String?> read({required String key}) async => _secrets[key];
  Future<void> write({required String key, required String value}) async {
    _secrets[key] = value;
  }

  Future<void> delete({required String key}) async {
    _secrets.remove(key);
  }
}

class Vault {
  Vault._();
  static final secure = _SessionSecrets();
  static Future<Vault> open(String root) async {
    await _open().toDart;
    return Vault._();
  }

  Map<String, String> _last = {};
  Future<Map<String, String>> _snapshot() async =>
      Map<String, String>.from(jsonDecode((await _readAll().toDart).toDart));

  Future<bool> matchesDemoAudio(String id) async {
    final digest = webDemos[id]?.audio;
    if (digest == null) return false;
    return (await _matchesSample(id.toJS, digest.toJS).toDart).toDart;
  }

  Future<Map<String, dynamic>> readAll() async {
    _last = await _snapshot();
    final source = (await _legacyRows(true.toJS).toDart)?.toDart;
    if (source != null) {
      final next = {..._last};
      final migration = jsonDecode(source);
      final demoIds = <String>[];
      for (final item in migration['items'] as List) {
        final m = legacyMeeting(item);
        if (_last.containsKey(m.id)) continue;
        if (next.containsKey(m.id)) throw const FormatException('原会议编号重复');
        final filename = item['filename'] as String? ?? '${m.id}.mp3';
        final found = (await _migrateAudio(
          m.id.toJS,
          filename.toJS,
          m.ms.toJS,
          (item['sample'] == true).toJS,
        ).toDart).toDart;
        if (!found) {
          m.error = '原会议缺少录音，已保留文字和任务信息';
          m.status = 'failed';
        }
        if (found && item['sample'] == true && webDemos.containsKey(m.id)) {
          demoIds.add(m.id);
        }
        next[m.id] = jsonEncode(m.toJson());
      }
      // A migration may itself create meetings. Their presence can't decide
      // whether to run the tour. Save the decision alongside the seed data.
      next.putIfAbsent(
        '_settings',
        () => jsonEncode({
          'onboarded': migration['fresh'] != true || _last.isNotEmpty,
          'webDemoIds': demoIds,
        }),
      );
      // Commit all metadata and the migration marker atomically. Audio writes
      // are keyed by stable id, so interrupted copies can safely be repeated.
      await _write(next, migrated: true);
      final reloaded = await _snapshot();
      if (reloaded.length != next.length ||
          next.keys.any((id) => reloaded[id] != next[id])) {
        throw const FormatException('迁移后会议校验失败，请保留原站点数据');
      }
      _last = reloaded;
    }
    final rows = {
      for (final row in _last.entries) row.key: jsonDecode(row.value),
    };
    final settings = rows['_settings'] ??= <String, dynamic>{};
    // Upgrade 1.1.1 once. Never infer a new demo after migration, even if
    // restoring an old backup into the very same empty library.
    final known = settings['webDemoIds'];
    settings['webDemoIds'] = [
      for (final id in webDemos.keys)
        if ((known == null || known is List && known.contains(id)) &&
            rows[id]?['id'] == id &&
            await matchesDemoAudio(id))
          id,
    ];
    return rows;
  }

  Future<void> patch(Map<String, String> records, List<String> removed) =>
      throw UnsupportedError('每日记录仅限手机');

  Future<void> replace(Map<String, String> records) => _write(records);

  Future<void> _write(
    Map<String, String> records, {
    bool migrated = false,
  }) async {
    final changes = {
      for (final row in records.entries)
        if (_last[row.key] != row.value) row.key: row.value,
    };
    final deleted = _last.keys.where((id) => !records.containsKey(id)).toList();
    if (!migrated && changes.isEmpty && deleted.isEmpty) return;
    try {
      await _replace(
        jsonEncode({
          'changes': changes,
          'deleted': deleted,
          'migrated': migrated,
        }).toJS,
      ).toDart;
    } catch (_) {
      throw PlatformException(
        code: 'storage',
        message: '保存失败，请检查浏览器空间和其他标签页，导出备份后刷新',
      );
    }
    _last = {...records};
  }
}
