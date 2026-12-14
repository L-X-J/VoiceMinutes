import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _FullDisk extends Fake implements Vault {
  @override
  Future<void> replace(Map<String, String> records) async =>
      throw StateError('full');
}

void main() {
  test('legacy meetings and snapshots keep independent nested actions', () {
    final data = Meeting(id: 'm', title: 'demo', dir: 'm').toJson()
      ..remove('revisions')
      ..remove('notes');
    final m = Meeting.fromJson(data, 'root');
    expect(m.revisions, isEmpty);
    final actions = [
      {'done': false},
    ];
    m.minutes = {'actions': actions};
    m.applyMinutes({'summary': 'new', 'actions': actions});
    actions.single['done'] = true;
    expect(m.revisions.single['minutes']['actions'][0]['done'], false);
    for (int i = 0; i < 15; i++) {
      m.applyMinutes({'summary': 'v$i'});
    }
    final copy = Meeting.fromJson(m.toJson(), 'root');
    expect(copy.revisions.length, 10);
    expect(copy.revisions.first['minutes']['summary'], 'v13');
  });
  test('failed edit rolls back both history and current minutes', () async {
    final local = Store()..db = _FullDisk();
    addTearDown(local.dispose);
    final m = Meeting(id: 'm', title: 'demo', dir: 'm')
      ..minutes = {'summary': 'old'};
    local.meetings.add(m);
    await expectLater(
      local.replaceMinutes(m, {'summary': 'new'}),
      throwsStateError,
    );
    expect(m.minutes['summary'], 'old');
    expect(m.revisions, isEmpty);
  });
  test(
    'speaker updates on restored minutes leave the saved version intact',
    () {
      final m = Meeting(id: 'm', title: 'demo', dir: 'm')
        ..minutes = {
          'actions': [
            {'ownerId': 'A'},
          ],
        };
      m.applyMinutes({'summary': 'another version'});
      m.applyMinutes(m.revisions.first['minutes']);
      m.minutes['actions'][0]['ownerId'] = 'B';
      expect(m.revisions.last['minutes']['actions'][0]['ownerId'], 'A');
    },
  );
}
