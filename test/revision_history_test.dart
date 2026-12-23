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
  test('both legacy and Markdown documents survive migration and reopen', () {
    final data = Meeting(id: 'm', title: 'demo', dir: 'm').toJson()
      ..['markdown'] = '# 当前文档'
      ..['markdownRevisions'] = [
        {'savedAt': '2026-02-02T00:00:00Z', 'markdown': '# 旧文档'},
      ]
      ..['minutes'] = {
        'summary': '原摘要',
        'actions': [
          {'text': '核对进度', 'done': true, 'ownerId': 'S1'},
        ],
        'speakerSummaries': [
          {'text': '进度正常', 'ownerId': 'S1'},
        ],
      }
      ..['names'] = {'S1': '张工'}
      ..['revisions'] = [
        {
          'savedAt': '2026-01-01T00:00:00Z',
          'minutes': {'summary': '原始版本'},
        },
      ]
      ..['checkpoint'] = {
        'agents': {},
        'structuredJob': {},
        'markdownJob': {'prompt': '保留'},
      };
    final m = Meeting.fromJson(data, 'root');
    expect(m.markdown, '# 当前文档');
    expect(
      m.markdownRevisions.first['markdown'],
      contains('- [x] 核对进度（负责人 张工）'),
    );
    expect(m.markdownRevisions.first['markdown'], contains('进度正常（张工）'));
    expect(m.markdownRevisions[1]['markdown'], '# 旧文档');
    expect(m.markdownRevisions.last['markdown'], contains('原始版本'));
    expect(m.checkpoint.keys, ['markdownJob']);
    final copy = Meeting.fromJson(m.toJson(), 'root');
    expect(copy.toJson(), m.toJson());
  });
  test('failed edit rolls back both history and current minutes', () async {
    final local = Store()..db = _FullDisk();
    addTearDown(local.dispose);
    final m = Meeting(id: 'm', title: 'demo', dir: 'm')..markdown = 'old';
    local.meetings.add(m);
    await expectLater(local.replaceMarkdown(m, 'new'), throwsStateError);
    expect(m.markdown, 'old');
    expect(m.markdownRevisions, isEmpty);
  });
}
