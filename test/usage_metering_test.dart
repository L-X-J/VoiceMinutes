import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/ai/catalog.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/pipeline.dart';
import 'package:voiceminutes/usage.dart';

const _messages = [
  {'role': 'user', 'content': 'private-transcript'},
];
const _tokens = {'input_tokens': 100, 'output_tokens': 25};
const _endpoint = TextEndpoint(
  provider: TextProvider.custom,
  baseUrl: 'https://example.org/private-tenant',
  model: 'team/chat',
  currency: 'USD',
  inputPrice: 2.5,
  outputPrice: 7.5,
);

http.Response _response(Map data, {int status = 200}) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), status);
http.Response _text(String result, {Object? usage = _tokens}) => _response({
  'choices': [
    {
      'message': {'content': result},
      'finish_reason': 'stop',
    },
  ],
  'usage': ?usage,
});
http.Response _stream(List<Map> frames, {bool done = true}) =>
    http.Response.bytes(
      utf8.encode(
        [
          for (final frame in frames) 'data: ${jsonEncode(frame)}\n\n',
          if (done) 'data: [DONE]\n\n',
        ].join(),
      ),
      200,
      headers: {'content-type': 'text/event-stream'},
    );

UsageSession _session(List<UsageRecord> records, {bool revision = false}) =>
    UsageSession(
      meetingId: 'm',
      mode: 'markdown',
      revision: revision,
      onRecord: (record) {
        UsageRecord.upsert(records, record);
      },
    );

Bailian _client(
  List<UsageRecord> records,
  http.Response Function(http.Request) send, {
  TextEndpoint endpoint = const TextEndpoint(),
  bool revision = false,
}) {
  final b = Bailian(
    'private-key',
    '',
    textKey: 'private-text-key',
    textEndpoint: endpoint,
    client: MockClient((request) async => send(request)),
  )..usage = _session(records, revision: revision);
  addTearDown(b.close);
  return b;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DeepSeek cumulative SSE separates reasoning and cache without adding either twice', () async {
    final rows = <UsageRecord>[];
    final client = _client(
      rows,
      (req) {
        expect(jsonDecode(req.body)['stream_options'], {'include_usage': true});
        return _stream([
          {
            'choices': [
              {
                'delta': {'reasoning_content': 'private-reasoning'},
              },
            ],
            'usage': {'prompt_tokens': 100, 'completion_tokens': 1},
          },
          {
            'choices': [
              {
                'delta': {'content': 'private-answer'},
                'finish_reason': 'stop',
              },
            ],
          },
          {
            'choices': [],
            'usage': {
              'prompt_tokens': 100,
              'completion_tokens': 20,
              'total_tokens': 120,
              'prompt_cache_hit_tokens': 30,
              'prompt_cache_miss_tokens': 70,
              'prompt_tokens_details': {'cached_tokens': 30},
              'completion_tokens_details': {'reasoning_tokens': 9},
              'secret': 'private-extension',
            },
          },
          {
            'usage': {'total_tokens': 120},
          },
        ]);
      },
      endpoint: const TextEndpoint(
        provider: TextProvider.deepseek,
        model: 'deepseek-flash',
      ),
      revision: true,
    );
    final deltas = <String>[];
    expect(
      await client.chatMarkdown(
        'private-instructions',
        _messages,
        onDelta: deltas.add,
      ),
      'private-answer',
    );
    expect(deltas, ['private-answer']);
    final row = rows.single;
    expect(row.stage, UsageStage.revision);
    expect(row.status, UsageStatus.success);
    expect(row.totalTokens, 120);
    expect(row.inputTokens, 100);
    expect(row.outputTokens, 20);
    expect(row.reasoningTokens, 9);
    expect(row.cachedTokens, 30);
    expect(row.cacheMissTokens, 70);
    expect(row.usageSource, UsageSource.api);
    expect(row.amountSource, AmountSource.reference);
    final p = row.price!;
    expect(
      row.amount,
      closeTo((70 * p.input! + 30 * p.cached! + 20 * p.output!) / 1e6, 1e-12),
    );
    expect(jsonEncode(row), isNot(contains('private')));
    expect(
      UsageRecord.readList([row.toJson(), row.toJson()]).single.toJson(),
      row.toJson(),
    );
  });

  test('Bailian JSON input/output, cache aliases and partial fields', () async {
    final rows = <UsageRecord>[];
    final b = _client(
      rows,
      (_) => _text(
        '{}',
        usage: {..._tokens, 'cache_hit_tokens': 25, 'cache_miss_tokens': 75},
      ),
    );
    await b.json('task', _messages, name: 'meeting_proofread');
    expect(rows.single.stage, UsageStage.proofread);
    expect(rows.single.totalTokens, 125);
    expect(
      rows.single.amount,
      closeTo((75 * .8 + 25 * .16 + 25 * 2) / 1e6, 1e-12),
    );
    final call = _session(rows).start(const TextEndpoint(), UsageStage.actions);
    call.absorb({
      'usage': {'input_tokens': 5, 'total_tokens': 9},
    });
    await call.finish(UsageStatus.success);
    expect(rows.last.outputTokens, 4);
    final incomplete = _session(rows)
        .start(const TextEndpoint(), UsageStage.actions);
    incomplete.absorb({
      'usage': {'total_tokens': 5},
    });
    await incomplete.finish(UsageStatus.success);
    expect(rows.last.totalTokens, 5);
    expect(rows.last.amount, isNull);
    expect(rows.last.costLabel, contains('用量不完整'));
  });

  test(
    'only an explicit debit with a currency is presented as provider billing',
    () async {
      final rows = <UsageRecord>[];
      final b = _client(
        rows,
        (_) => _text(
          'done',
          usage: {
            ..._tokens,
            'billing': {
              'charged_amount': '0.00123',
              'currency': 'USD',
              'private': 'private-extension',
            },
          },
        ),
      );
      await b.chatMarkdown('prompt', _messages);
      expect(rows.single.amountSource, AmountSource.charged);
      expect(rows.single.amount, .00123);
      expect(rows.single.currency, 'USD');
      expect(jsonEncode(rows), isNot(contains('private')));
      final malformed = _session(rows)
          .start(const TextEndpoint(), UsageStage.actions);
      malformed.absorb({
        'usage': {
          'input_tokens': 'private-key',
          'completion_tokens': -2,
          'charged_amount': 5,
        },
      });
      await malformed.finish(UsageStatus.success);
      expect(rows.last.usageSource, UsageSource.unknown);
      expect(rows.last.amount, isNull);
      expect(rows.last.costLabel, '服务商未返回用量');
    },
  );

  test('custom settings keep the checkpoint key and prices local, missing usage remains unknown', () async {
    final old = TextEndpoint.fromJson({
      'provider': 'custom',
      'model': _endpoint.model,
      'baseUrl': _endpoint.baseUrl,
    });
    expect(old.identity, _endpoint.identity);
    expect(
      TextEndpoint.fromJson(_endpoint.toJson()).toJson(),
      _endpoint.toJson(),
    );
    for (final bad in [-1, double.nan, '5', double.infinity]) {
      expect(
        () => TextEndpoint.fromJson({..._endpoint.toJson(), 'inputPrice': bad}),
        throwsA(isA<ProcessingFailure>()),
      );
    }
    final rows = <UsageRecord>[];
    final b = _client(rows, (req) {
      final body = jsonDecode(req.body);
      for (final key in [
        'stream_options',
        'inputPrice',
        'outputPrice',
        'currency',
      ]) {
        expect(body.containsKey(key), isFalse);
      }
      return _text('private-answer', usage: rows.isEmpty ? null : _tokens);
    }, endpoint: _endpoint);
    await b.chatMarkdown('private-prompt', _messages);
    expect(rows.single.amount, isNull);
    expect(rows.single.summary, '服务商未返回用量');
    await b.chatMarkdown('private-prompt', _messages);
    final snapshot = UsageRecord.fromJson(jsonDecode(jsonEncode(rows.last)));
    expect(snapshot.amount, closeTo(.0004375, 1e-12));
    expect(snapshot.currency, 'USD');
    expect(snapshot.price!.input, 2.5);
    expect(snapshot.toJson(), rows.last.toJson());
    final c = _client(rows, (_) => _text('ok'), endpoint: old);
    await c.chatMarkdown('private-prompt', _messages);
    expect(rows.last.amount, isNull);
    expect(rows.last.totalTokens, 125);
    expect(rows.last.costLabel, '暂无价格信息');
    expect(jsonEncode(rows), isNot(contains('private')));
    expect(snapshot.price!.input, 2.5);
  });

  test(
    'explicit stream_options rejection removes just that field, only once',
    () async {
      final rows = <UsageRecord>[];
      var calls = 0;
      final b = _client(rows, (req) {
        final payload = jsonDecode(req.body);
        calls++;
        if (calls == 1) {
          expect(payload['stream_options'], {'include_usage': true});
          return _response({
            'error': {'param': 'stream_options.include_usage'},
          }, status: 400);
        }
        expect(payload.containsKey('stream_options'), isFalse);
        return _text('ok');
      });
      for (var i = 0; i < 2; i++) {
        expect(await b.chatMarkdown('test', _messages), 'ok');
      }
      expect(calls, 3);
      expect(rows.first.status, UsageStatus.failed);
      expect(rows.first.amount, isNull);
      expect(rows.map((r) => r.id).toSet(), hasLength(3));
      expect(rows.map((r) => r.taskId).toSet(), hasLength(1));
      final charged = _client(
        rows,
        (_) => _response({
          'error': {'param': 'stream_options'},
          'usage': _tokens,
        }, status: 400),
      );
      await expectLater(
        charged.chatMarkdown('test', _messages),
        throwsA(isA<ProcessingFailure>()),
      );
      expect(rows, hasLength(4));
      expect(rows.last.amount, isPositive);
      expect(rows.last.status, UsageStatus.failed);
    },
  );

  test('truncated streams retain their final counters. Stop and disconnect do not resubmit', () async {
    for (final how in ['cancel', 'disconnect', 'length']) {
      final rows = <UsageRecord>[];
      final b = _client(
        rows,
        (_) => _stream([
          {
            'choices': [
              {
                'delta': {'content': 'partial'},
                'finish_reason': how == 'length' ? 'length' : 'stop',
              },
            ],
            if (how != 'length') 'usage': _tokens,
          },
          if (how == 'length') {'choices': [], 'usage': _tokens},
        ], done: how != 'disconnect'),
      );
      await expectLater(
        b.chatMarkdown(
          'prompt',
          _messages,
          onDelta: (_) {
            if (how == 'cancel') b.close();
          },
        ),
        throwsA(isA<ProcessingFailure>()),
      );
      expect(
        rows.single.status,
        how == 'cancel' ? UsageStatus.cancelled : UsageStatus.failed,
      );
      expect(rows.single.totalTokens, 125);
      expect(rows.single.amount, isPositive);
    }
  });

  test('token-priced speech uses returned counts and duration. A local estimate never invents tokens', () async {
    final rows = <UsageRecord>[];
    final b = _client(
      rows,
      (_) => _response({
        'output': {'text': 'private-transcript'},
        if (rows.isEmpty)
          'usage': {
            'duration': 6,
            'input_tokens': 78,
            'input_tokens_details': {'audio_tokens': 78},
            'output_tokens': 31,
          },
      }),
    );
    final wav = wav16k(Uint8List(6200 * 32));
    await b.diarize(wav, 6200);
    expect(rows.single.stage, UsageStage.asr);
    expect(rows.single.durationMs, 6000);
    expect(rows.single.audioTokens, 78);
    expect(rows.single.totalTokens, 109);
    expect(rows.single.amount, closeTo(.0001461, 1e-12));
    await b.diarize(wav, 6200);
    expect(rows.last.durationMs, 6200);
    expect(rows.last.usageSource, UsageSource.estimated);
    expect(rows.last.amountSource, AmountSource.estimated);
    expect(rows.last.inputTokens, isNull);
    expect(rows.last.totalTokens, isNull);
    expect(rows.last.amount, isPositive);
  });

  test(
    'Filetrans poll resumes the same charge even if the first download fails',
    () async {
      final rows = <UsageRecord>[];
      var downloads = 0;
      Future<void> resume() async {
        final b = _client(rows, (req) {
          expect(req.method, 'GET');
          if (req.url.path.startsWith('/api/v1/tasks/')) {
            return _response({
              'usage': {'duration': 5, ..._tokens},
              'output': {
                'task_id': 'private-task',
                'task_status': 'SUCCEEDED',
                'results': [
                  {
                    'subtask_status': 'SUCCEEDED',
                    'transcription_url':
                        'https://app.aliyuncs.com/example?private',
                  },
                ],
              },
            });
          }
          if (downloads++ == 0) return http.Response('private', 403);
          return _response({
            'transcripts': [
              {'channel_id': 0, 'text': 'private-transcript'},
            ],
          });
        });
        await b.fileTranscribe(
          model: Bailian.fileModel,
          durationMs: 5100,
          read: (_, _) => throw StateError('no upload'),
          report: (_, _) async {},
          check: () {},
          taskId: 'private-task',
          onTask: (_) => throw StateError('no submit'),
        );
      }

      await expectLater(resume(), throwsA(isA<ProcessingFailure>()));
      final snapshot = rows.single.toJson();
      await resume();
      expect(rows.single.totalTokens, 125);
      expect(rows.single.durationMs, 5000);
      expect(rows.single.toJson(), snapshot);
      expect(jsonEncode(rows), isNot(contains('private')));
    },
  );

  test('speech billed by duration, Beijing time bands, cache, long context, and tiny amounts', () async {
    final rows = <UsageRecord>[];
    final call = _session(rows).start(
      const TextEndpoint(model: 'qwen-audio-3.0-asr-flash-filetrans'),
      UsageStage.asr,
    );
    call.absorb({
      'usage': {'duration': 90},
    });
    await call.finish(UsageStatus.success);
    expect(rows.single.amount, closeTo(90 * .00022, 1e-12));
    expect(rows.single.totalTokens, isNull);
    final monday = DateTime.utc(2026, 12, 14, 1);
    PriceSnapshot rates(
      String model,
      int tokens, {
      TextProvider provider = TextProvider.bailian,
      int hours = 0,
    }) => PriceSnapshot.resolve(
      TextEndpoint(model: model, provider: provider),
      inputTokens: tokens,
      at: monday.add(Duration(hours: hours)),
    )!;
    expect(rates('qwen-plus', 128000).input, .8);
    expect(rates('qwen-plus', 128001).output, 20);
    expect(rates('qwen-plus', 256001).output, 48);
    expect(rates('qwen3.7-flash', 32001).input, .6);
    expect(rates('qwen3.7-plus', 256001).input, 6);
    expect(rates('qwen3.6-flash', 256001).output, 28.8);
    expect(rates('qwen-flash', 256001).output, 12);
    expect(
      rates(
        'qwen4-max',
        5000,
      ).cost(inputTokens: 5000, outputTokens: 2, cachedTokens: 3),
      isNull,
    );
    expect(rates('deepseek-v4.1-flash', 2).input, 2);
    expect(rates('deepseek-v4.1-flash', 2, hours: 13).input, 1);
    expect(rates('deepseek-v4-pro', 2).input, 12);
    expect(
      rates('deepseek-v4-pro', 2, provider: TextProvider.deepseek).input,
      9,
    );
    expect(
      rates(
        'deepseek-v4-pro',
        2,
        provider: TextProvider.deepseek,
        hours: 3,
      ).input,
      4.5,
    );
    expect(
      rates(
        'deepseek-flash',
        2,
        provider: TextProvider.deepseek,
        hours: 120,
      ).cached,
      .02,
    );
    final tiny = _session(rows)
        .start(const TextEndpoint(model: 'qwen-flash'), UsageStage.markdown);
    tiny.absorb({
      'usage': {'input_tokens': 1, 'output_tokens': 0},
    });
    await tiny.finish(UsageStatus.success);
    expect(rows.last.costLabel, contains('<¥0.000001'));
  });

  test(
    'parallel Agent stages, paid failure, checkpoint resume and regeneration',
    () async {
      var meeting = Meeting(id: 'm', title: 'private', dir: '')
        ..segments = [
          Segment(
            id: 't0',
            start: 0,
            end: 500,
            speaker: 'S1',
            raw: 'private-transcript',
          ),
        ];
      var failVerify = true;
      Future<void> run() =>
          Pipeline(
            key: 'private-key',
            client: MockClient((req) async {
              final name = jsonDecode(
                req.body,
              )['response_format']['json_schema']['name'];
              if (name == 'meeting_verify' && failVerify) {
                failVerify = false;
                return _response({'usage': _tokens}, status: 500);
              }
              return _text(switch (name) {
                'meeting_proofread' => '{"edits":[]}',
                'meeting_decisions' => '{"decisions":[],"proposals":[]}',
                'meeting_actions' => '{"actions":[]}',
                _ => '{"summary":"private-answer","speakerSummaries":[],"decisions":[],"proposals":[],"actions":[],"uncertainties":[]}',
              });
            }),
          ).run(
            meeting,
            read: (_, _) => throw StateError('no ASR'),
            save: () async {},
          );
      await expectLater(run(), throwsA(isA<ProcessingFailure>()));
      expect(
        meeting.usage.map((r) => r.stage),
        unorderedEquals([
          UsageStage.proofread,
          UsageStage.actions,
          UsageStage.decisions,
          UsageStage.verify,
        ]),
      );
      expect(meeting.usage.last.status, UsageStatus.failed);
      meeting = Meeting.fromJson(jsonDecode(jsonEncode(meeting)), 'local');
      await run();
      expect(meeting.usage, hasLength(5));
      expect(meeting.usage.last.stage, UsageStage.verify);
      expect(meeting.usage.fold<int>(0, (sum, r) => sum + r.totalTokens!), 625);
      await run();
      expect(meeting.usage, hasLength(9));
      expect(meeting.usage.map((r) => r.id).toSet(), hasLength(9));
      expect(jsonEncode(meeting.usage), isNot(contains('private')));
    },
  );

  test('long Markdown drafts and final synthesis accumulate exactly once per request', () async {
    final meeting = Meeting(id: 'm', title: 'private', dir: '')
      ..minuteMode = MinuteMode.markdown
      ..segments = [
        Segment(
          id: 't0',
          start: 0,
          end: 500,
          speaker: 'S1',
          raw: '素材。' * 18000,
        ),
      ];
    var calls = 0;
    await Pipeline(
      key: 'private-key',
      textKey: 'private-text-key',
      textEndpoint: _endpoint,
      client: MockClient((req) async {
        calls++;
        return _text('private-answer');
      }),
    ).run(
      meeting,
      read: (_, _) => throw StateError('no ASR'),
      save: () async {},
    );
    expect(calls, greaterThan(2));
    expect(meeting.usage, hasLength(calls));
    expect(meeting.usage.last.stage, UsageStage.markdownMerge);
    expect(
      meeting.usage
          .take(calls - 1)
          .every((r) => r.stage == UsageStage.markdownPart),
      isTrue,
    );
    expect(
      meeting.usage.fold<int>(0, (sum, r) => sum + r.totalTokens!),
      125 * calls,
    );
    expect(jsonEncode(meeting.usage), isNot(contains('private')));
  });
  test('online standard cached price is scoped to the first tier and frozen for history', () async {
    Future<void> refresh(double rate) => ModelCatalog.fetch(
      'private-key',
      '',
      client: MockClient(
        (req) async => _response({
          'data': [
            {
              'id': 'qwen3.7-flash',
              'prices': [
                {
                  'range_name': 'Default',
                  'prices': [
                    for (final key in [
                      'input_token',
                      'output_token',
                      'cached_token',
                    ])
                      {
                        'type': key,
                        'price_unit': '每百万tokens',
                        'price': key == 'cached_token' ? rate : 3.0,
                      },
                  ],
                },
              ],
            },
          ],
        }),
      ),
    );
    await refresh(.35);
    final rows = <UsageRecord>[];
    const endpoint = TextEndpoint(model: 'qwen3.7-flash');
    final b = _client(
      rows,
      (_) => _text('ok', usage: {..._tokens, 'cached_tokens': 10}),
      endpoint: endpoint,
    );
    await b.chatMarkdown('test', _messages);
    final original = rows.single.toJson();
    expect(rows.single.price!.cached, .35);
    expect(rows.single.amount, closeTo((115 * 3 + 10 * .35) / 1e6, 1e-12));
    await refresh(.05);
    expect(
      PriceSnapshot.resolve(
        endpoint,
        inputTokens: 100,
        at: DateTime.now(),
      )!.cached,
      .05,
    );
    expect(
      PriceSnapshot.resolve(
        endpoint,
        inputTokens: 33000,
        at: DateTime.now(),
      )!.cached,
      .12,
    );
    expect(UsageRecord.readList([original]).single.toJson(), original);
  });

  test(
    'Filetrans errors with usage survive untrusted follow-up task IDs',
    () async {
      final rows = <UsageRecord>[];
      for (final matched in [true, false]) {
        final b = _client(
          rows,
          (_) => _response({
            'usage': {'duration': 5, ..._tokens},
            'output': {
              'task_id': matched ? 'private-task' : 'wrong',
              'task_status': 'FAILED',
            },
          }, status: matched ? 500 : 200),
        );
        await expectLater(
          b.fileTranscribe(
            model: Bailian.fileModel,
            durationMs: 5100,
            read: (_, _) => throw StateError('no upload'),
            report: (_, _) async {},
            check: () {},
            taskId: 'private-task',
            onTask: (_) => throw StateError('no submit'),
          ),
          throwsA(isA<ProcessingFailure>()),
        );
        expect(rows.single.totalTokens, 125);
        expect(rows.single.amount, isPositive);
        expect(rows.single.status, UsageStatus.failed);
      }
    },
  );
}
