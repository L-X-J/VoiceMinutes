import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';

const _task = 'meeting-test';
const _apiHost = 'llm-notes.cn-beijing.maas.aliyuncs.com';
const _storage = 'https://dashscope-file.oss-cn-beijing.aliyuncs.com';
const _link =
    'https://dashscope-result-bj.oss-cn-beijing.aliyuncs.com/result.json?Signature=private';
http.Response _json(Object body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
http.Response _done({String link = _link, String subtask = 'SUCCEEDED'}) =>
    _json({
      'output': {
        'task_status': 'SUCCEEDED',
        'task_id': _task,
        'results': [
          {'subtask_status': subtask, 'transcription_url': link},
        ],
      },
    });

http.Response _uploaded(http.Request req) {
  expect(req.followRedirects, isFalse);
  if (req.url.path == '/api/v1/uploads') {
    expect(req.url.host, _apiHost);
    expect(req.url.queryParameters['model'], Bailian.fileModel);
    return _json({
      'data': {
        'upload_host': _storage,
        'upload_dir': 'test/abc',
        'signature': 'sig',
        'policy': 'abc',
        'oss_access_key_id': 'test',
        'x_oss_object_acl': 'private',
        'x_oss_forbid_overwrite': 'true',
      },
    });
  }
  if (req.url.origin == _storage) {
    expect(req.headers.containsKey('authorization'), isFalse);
    return http.Response('', 200);
  }
  expect(req.method, 'POST');
  expect(req.url.host, _apiHost);
  expect(req.url.path, '/api/v1/services/audio/asr/transcription');
  expect(req.headers['authorization'], 'Bearer test');
  expect(req.headers['X-DashScope-Async'], 'enable');
  expect(req.headers['X-DashScope-OssResourceResolve'], 'enable');
  final body = jsonDecode(utf8.decode(req.bodyBytes));
  expect(body['model'], Bailian.fileModel);
  expect(body['parameters'], {'diarization_enabled': true});
  expect(
    (body['input']['file_urls'] as List).single,
    startsWith('oss://test/abc/'),
  );
  return _json({
    'output': {'task_id': _task, 'task_status': 'PENDING'},
  });
}

http.Response _results(http.Request req) {
  expect(req.url.toString(), _link);
  expect(req.followRedirects, isFalse);
  expect(req.headers.containsKey('authorization'), isFalse);
  return _json({
    'transcripts': [
      {
        'channel_id': 0,
        'text': '合并输出不要重复',
        'sentences': [
          {'speaker_id': 0, 'begin_time': 100, 'end_time': 500, 'text': '甲'},
          {'speaker_id': '4', 'begin_time': 510, 'end_time': 790, 'text': '乙'},
          {'speaker_id': 0, 'begin_time': 800, 'end_time': 990, 'text': '甲继续'},
          {'begin_time': 1000, 'end_time': 1400, 'text': '无标签'},
        ],
      },
    ],
  });
}

Bailian _client(Future<http.Response> Function(http.Request req) handler) {
  final c = Bailian(
    'test',
    'llm-notes',
    asrModel: Bailian.fileModel,
    client: MockClient(handler),
  );
  addTearDown(c.close);
  return c;
}

void main() {
  test(
    'submit once, save before polling, fetch mono result without bearer',
    () async {
      String? saved;
      var submitted = 0, polled = 0;
      final cloud = _client((req) async {
        if (req.url.path == '/api/v1/tasks/$_task') {
          expect(saved, _task);
          expect(req.headers['authorization'], 'Bearer test');
          expect(req.url.host, _apiHost);
          expect(req.method, 'GET');
          expect(req.followRedirects, isFalse);
          polled++;
          if (polled == 1) {
            return _json({
              'output': {'task_id': _task, 'task_status': 'RUNNING'},
            });
          }
          return _done();
        }
        if (req.url.path == '/result.json') return _results(req);
        if (req.url.path.endsWith('transcription')) submitted++;
        return _uploaded(req);
      });
      var progress = 0.0;
      final rows = await cloud.fileTranscribe(
        model: Bailian.fileModel,
        durationMs: 1600,
        read: (a, b) async => Uint8List((b - a) * 32),
        report: (label, fraction) async {
          expect(label, isNotEmpty);
          expect(fraction, inInclusiveRange(progress, 1));
          progress = fraction;
        },
        check: () {},
        taskId: null,
        onTask: (id) async => saved = id,
      );
      expect(progress, 1);
      expect(submitted, 1);
      expect(polled, 2);
      expect(rows.map((r) => r['speaker']), [
        'local0',
        'local4',
        'local0',
        'unknown',
      ]);
      expect(rows.map((r) => r['text']), ['甲', '乙', '甲继续', '无标签']);
      expect(rows[2]['start'], 800);
      expect(rows[2]['end'], 990);
    },
  );

  test('resume by task id skips audio upload and submission', () async {
    final cloud = _client((req) async {
      expect(req.method, 'GET');
      if (req.url.path == '/api/v1/tasks/$_task') return _done();
      return _results(req);
    });
    final rows = await cloud.fileTranscribe(
      model: Bailian.fileModel,
      durationMs: 7200000,
      read: (a, b) async => fail('attempted upload'),
      report: (_, _) async {},
      check: () {},
      taskId: _task,
      onTask: (_) async => fail('new task'),
    );
    expect(rows, hasLength(4));
  });

  test('expired, failed, redirected or untrusted responses do not resubmit or expose URLs', () async {
    for (final reply in [
      _done(
        link: 'https://aliyuncs.com.example.com/result.json?Signature=private',
      ),
      _done(
        link: 'http://dashscope-result-bj.oss-cn-beijing.aliyuncs.com/result.json',
      ),
      _done(subtask: 'FAILED'),
      _json({
        'output': {'task_status': 'UNKNOWN', 'message': 'private'},
      }),
      _done(),
    ]) {
      final cloud = _client((req) async {
        expect(req.method, 'GET');
        if (req.url.path == '/api/v1/tasks/$_task') return reply;
        expect(req.url.toString(), _link);
        expect(req.headers.containsKey('authorization'), isFalse);
        expect(req.followRedirects, isFalse);
        return http.Response(
          'private',
          302,
          headers: {'location': 'https://example.org/'},
        );
      });
      await expectLater(
        cloud.fileTranscribe(
          model: Bailian.fileModel,
          durationMs: 1800,
          read: (a, b) async => fail('attempted upload'),
          report: (_, _) async {},
          check: () {},
          taskId: _task,
          onTask: (_) async => fail('new task'),
        ),
        throwsA(
          isA<ProcessingFailure>().having(
            (e) => e.message,
            'message',
            isNot(contains('private')),
          ),
        ),
      );
    }
  });

  test(
    'file probe uses actual upload, async model and selected text service',
    () async {
      var calls = 0;
      final cloud = _client((req) async {
        calls++;
        if (req.url.path == '/api/v1/tasks/$_task') return _done();
        if (req.url.path == '/result.json') return _results(req);
        if (req.url.path == '/compatible-mode/v1/chat/completions') {
          expect(utf8.decode(req.bodyBytes), isNot(contains('甲乙甲继续无标签')));
          expect(utf8.decode(req.bodyBytes), contains('meeting_decisions'));
          return _json({
            'choices': [
              {
                'message': {
                  'content': '{"decisions":[{"text":"同意周五发布。","evidenceSegmentIds":["t0"]}],"proposals":[]}',
                },
              },
            ],
          });
        }
        return _uploaded(req);
      });
      await cloud.probe(wav16k(Uint8List(1600 * 32)));
      expect(calls, 6);
    },
  );

  test('a local stop after POST still persists the accepted task before cancellation', () async {
    var cancelled = false;
    String? saved;
    var submissions = 0;
    final cloud = _client((req) async {
      if (req.url.path.endsWith('/transcription')) {
        submissions++;
        cancelled = true;
      }
      return _uploaded(req);
    });
    await expectLater(
      cloud.fileTranscribe(
        model: Bailian.fileModel,
        durationMs: 1600,
        read: (a, b) async => Uint8List((b - a) * 32),
        report: (_, _) async {},
        check: () {
          if (cancelled) throw const ProcessingFailure('stop');
        },
        taskId: null,
        onTask: (id) async => saved = id,
      ),
      throwsA(
        isA<ProcessingFailure>().having((e) => e.message, 'message', 'stop'),
      ),
    );
    expect(saved, _task);
    expect(submissions, 1);
  });

  test('no retry if the submit response is lost or unclear', () async {
    var submissions = 0;
    final cloud = _client((req) async {
      if (req.url.path.endsWith('/transcription')) {
        submissions++;
        throw http.ClientException('private');
      }
      return _uploaded(req);
    });
    await expectLater(
      cloud.fileTranscribe(
        model: Bailian.fileModel,
        durationMs: 1600,
        read: (a, b) async => Uint8List((b - a) * 32),
        report: (_, _) async {},
        check: () {},
        taskId: null,
        onTask: (_) async => fail('not confirmed'),
      ),
      throwsA(
        isA<ProcessingFailure>()
            .having((e) => e.message, 'message', contains('可能已计费'))
            .having((e) => e.message, 'message', isNot(contains('private'))),
      ),
    );
    expect(submissions, 1);
  });
}
