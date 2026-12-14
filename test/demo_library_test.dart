import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/ai/text_endpoint.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/platforms/demo_library.dart';
import 'package:voiceminutes/platforms/legacy_web.dart';
import 'package:voiceminutes/usage.dart';

void main() {
  final rows =
      jsonDecode(File('web/demo/samples.json').readAsStringSync()) as List;
  final settings = {'webDemoIds': webDemos.keys.toList()};
  Meeting load() => legacyMeeting(rows.first);

  test(
    'all 1.1.1 starter recordings and pristine rows match the pinned digests',
    () {
      expect(rows, hasLength(webDemos.length));
      final demos = DemoLibrary();
      for (final row in rows) {
        final item = legacyMeeting(row);
        final bytes = File('web/demo/${item.id}.mp3').readAsBytesSync();
        expect(sha256.convert(bytes).toString(), webDemos[item.id]?.audio);
        final map = item.toJson()..['progress'] = 1;
        final reloaded = Meeting.fromJson(jsonDecode(jsonEncode(map)), 'audio');
        demos.register(reloaded, map, settings);
        expect(demos.canClear(reloaded), isTrue);
        expect(demos.canClear(item), isFalse);
      }
    },
  );

  test(
    'identical restored copies, user imports and title matches stay protected',
    () {
      final demo = load();
      final imported = load()..id = 'imported';
      final restored = Meeting.fromJson(demo.toJson(), 'audio');
      final demos = DemoLibrary();
      demos.register(demo, demo.toJson(), {});
      expect(demos.canClear(demo), isFalse);
      demos.register(demo, demo.toJson(), settings);
      demos.register(imported, imported.toJson(), {
        'webDemoIds': [imported.id],
      });
      expect(demos.canClear(demo), isTrue);
      expect(demos.canClear(imported), isFalse);
      expect(demos.canClear(restored), isFalse);
      expect(demos.preferences([restored, imported])['webDemoIds'], isEmpty);
      demos.forget(demo);
      expect(demos.idsIn([demo]), isEmpty);
    },
  );

  test('all edits, history, workflow status and usage prevent cleanup', () {
    for (final edit in <void Function(Meeting)>[
      (m) => m.title += ' 演示',
      (m) => m.notes = '私人笔记',
      (m) => m.names['S1'] = '某人',
      (m) => m.segments.first.text += '文字',
      (m) => m.tags.add('保留'),
      (m) => m.favorite = true,
      (m) => m.marks.add(222),
      (m) => m.archived = true,
      (m) => m.minutes['summary'] += '补充',
      (m) => m.revisions.add({'minutes': {}}),
      (m) => m.applyMarkdown('# 新内容'),
      (m) => m.markdownRevisions.add({'markdown': '草稿'}),
      (m) => m.checkpoint['taskId'] = 'resume',
      (m) => m.usage.add(
        UsageRecord(
          id: 'call',
          taskId: 'test',
          meetingId: m.id,
          mode: 'structured',
          time: DateTime.utc(2026),
          stage: UsageStage.revision,
          provider: TextProvider.bailian,
          model: 'test',
          status: UsageStatus.cancelled,
        ),
      ),
    ]) {
      final m = load();
      final demos = DemoLibrary()..register(m, m.toJson(), settings);
      expect(demos.canClear(m), isTrue);
      edit(m);
      expect(demos.canClear(m), isFalse);
    }
  });

  test('unknown data in an old row fails closed across subsequent saves', () {
    final m = load();
    final before = DemoLibrary();
    before.register(m, {...m.toJson(), 'unexpected': 'data'}, settings);
    expect(before.canClear(m), isFalse);
    final after = DemoLibrary()
      ..register(m, m.toJson(), before.preferences([m]));
    expect(after.canClear(m), isFalse);
  });
}
