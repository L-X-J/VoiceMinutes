import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/pipeline.dart';

const prompt = ' 整理为时间线。\n无需标题。  ';
const document = '  # 里程碑\r\n\r\n- 甲：周一  \n\n';
const custom = TextEndpoint(
  provider: TextProvider.custom,
  model: 'example',
  baseUrl: 'https://example.org/tenant/v1',
  strictSchema: true,
  effort: ThinkingEffort.medium,
);

Meeting meeting([String text = '周一上线。']) =>
    Meeting(id: 'test', title: '隐私标题', dir: '', ms: 4000)
      ..minuteMode = MinuteMode.markdown
      ..segments = [
        Segment(
          id: 't0',
          start: 100,
          end: 2900,
          speaker: 'S1',
          raw: '原话',
          text: text,
        ),
      ]
      ..names = {'S1': '甲'}
      ..minutes = {'summary': '手写结构化'}
      ..markdown = '原正文';

http.Response reply(String content, {String? finish = 'stop'}) =>
    http.Response.bytes(
      utf8.encode(
        jsonEncode({
          'choices': [
            {
              'message': {'content': content},
              'finish_reason': ?finish,
            },
          ],
        }),
      ),
      200,
    );

String event(String text, {bool stop = false}) =>
    'data: ${jsonEncode({
      'choices': [
        {
          'delta': {'content': text},
          if (stop) 'finish_reason': 'stop',
        },
      ],
    })}\r\n\r\n';

const end = 'data: [DONE]\n\n';
const sseHeaders = {'content-type': 'text/event-stream'};

Future<void> run(
  Meeting m,
  http.Client client, {
  TextEndpoint endpoint = const TextEndpoint(),
  String instructions = prompt,
  void Function(String)? preview,
  Future<void> Function()? save,
  bool approved = false,
}) =>
    Pipeline(
      key: 'speech',
      textKey: 'text',
      textEndpoint: endpoint,
      client: client,
    ).run(
      m,
      read: (a, b) =>
          throw StateError('completed transcript must never read PCM'),
      save: save ?? () async {},
      onMarkdownDelta: preview,
      markdownPrompt: instructions,
      allowModelChange: approved,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('all providers stream raw text with exact instructions and no schema or agent calls', () async {
    for (final endpoint in [
      const TextEndpoint(),
      const TextEndpoint(
        provider: TextProvider.deepseek,
        model: 'deepseek-flash',
        effort: ThinkingEffort.high,
      ),
      custom,
    ]) {
      final m = meeting();
      var requests = 0;
      final deltas = <String>[];
      final client = MockClient.streaming((req, stream) async {
        requests++;
        final body = jsonDecode(utf8.decode(await stream.toBytes()));
        expect(req.url.path, endsWith('/chat/completions'));
        expect(
          req.headers['Authorization'],
          endpoint.provider == TextProvider.bailian
              ? 'Bearer speech'
              : 'Bearer text',
        );
        expect(body['stream'], true);
        expect(body['model'], endpoint.model);
        expect(body.containsKey('response_format'), false);
        for (final e in endpoint.thinkingParameters.entries) {
          expect(body[e.key], e.value);
        }
        final messages = body['messages'];
        expect(messages.first, {'role': 'system', 'content': prompt});
        expect(
          messages.last['content'],
          allOf(
            contains('甲'),
            contains('周一上线'),
            contains('100,2900'),
            isNot(contains('隐私标题')),
            isNot(contains('原话')),
          ),
        );
        final bytes = utf8.encode(
          'data: {"choices":[{"delta":{"reasoning_content":"private"}}]}\n\n'
          '${event(document.substring(0, 5))}${event(document.substring(5), stop: true)}$end',
        );
        return http.StreamedResponse(
          Stream.fromIterable(bytes.map((b) => [b])),
          200,
          headers: sseHeaders,
        );
      });
      await run(
        m,
        client,
        endpoint: endpoint,
        preview: (delta) {
          expect(m.markdown, '原正文');
          deltas.add(delta);
        },
      );
      expect(requests, 1);
      expect(deltas, hasLength(2));
      expect(deltas.join(), document);
      expect(m.markdown, document);
      expect(m.markdownRevisions.single['markdown'], '原正文');
      expect(m.minutes, {'summary': '手写结构化'});
      expect(m.revisions, isEmpty);
      expect(m.segments.single.raw, '原话');
      expect(m.checkpoint, isEmpty);
      expect(m.progress, 1);
    }
  });

  test(
    'Markdown probe validates a synthetic phrase without structured output',
    () async {
      final client = Bailian(
        'mock',
        '',
        client: MockClient((req) async {
          expect(
            jsonDecode(utf8.decode(req.bodyBytes))['response_format'],
            isNull,
          );
          return reply('同意周五发布。');
        }),
      );
      addTearDown(client.close);
      await client.probeText(markdown: true);
    },
  );

  test(
    'interrupted replies, refusals and whitespace keep prior complete versions',
    () async {
      for (final response in [
        reply(' \n\t'),
        reply(document, finish: null),
        reply(document, finish: 'length'),
        reply(document, finish: 'content_filter'),
        http.Response.bytes(
          utf8.encode(event(document) + end),
          200,
          headers: sseHeaders,
        ),
        http.Response.bytes(
          utf8.encode(event(document, stop: true)),
          200,
          headers: sseHeaders,
        ),
        http.Response('private', 500),
        http.Response('private', 400),
      ]) {
        final m = meeting();
        var count = 0;
        await expectLater(
          run(
            m,
            MockClient((req) async {
              count++;
              return response;
            }),
          ),
          throwsA(
            isA<ProcessingFailure>().having(
              (e) => e.message,
              'private',
              isNot(contains('private')),
            ),
          ),
        );
        expect(count, 1);
        expect(m.markdown, '原正文');
        expect(m.markdownRevisions, isEmpty);
        expect(m.minutes['summary'], '手写结构化');
        expect(m.checkpoint['markdownJob']['memo'], isEmpty);
      }
    },
  );

  test(
    'cancel during streaming and preview failure never publish a prefix',
    () async {
      for (final cancel in [false, true]) {
        final m = meeting();
        final p = Pipeline(
          key: 'mock',
          client: MockClient(
            (req) async => http.Response.bytes(
              utf8.encode(event('首段') + event('后续', stop: true) + end),
              200,
              headers: sseHeaders,
            ),
          ),
        );
        await expectLater(
          p.run(
            m,
            read: (_, _) => throw StateError('ASR'),
            save: () async {},
            onMarkdownDelta: (delta) {
              if (cancel) {
                p.cancel();
              } else {
                throw StateError('preview closed');
              }
            },
          ),
          throwsA(isA<ProcessingFailure>()),
        );
        expect(m.markdown, '原正文');
        expect(m.markdownRevisions, isEmpty);
        expect(m.checkpoint['markdownJob']['memo'], isEmpty);
      }
    },
  );

  test(
    'idle timeout redacts upstream content and never resends the request',
    () async {
      final stream = StreamController<List<int>>();
      var calls = 0;
      final b = Bailian(
        'mock',
        '',
        textIdleTimeout: const Duration(milliseconds: 60),
        client: MockClient.streaming((req, _) async {
          calls++;
          stream.add(utf8.encode(event('private')));
          return http.StreamedResponse(stream.stream, 200, headers: sseHeaders);
        }),
      );
      addTearDown(b.close);
      await expectLater(
        b.chatMarkdown(prompt, const [
          {'role': 'user', 'content': '资料'},
        ]),
        throwsA(
          isA<ProcessingFailure>().having(
            (e) => e.message,
            'timeout',
            allOf(contains('超时'), isNot(contains('private'))),
          ),
        ),
      );
      await stream.close();
      expect(calls, 1);
    },
  );

  test('single long turn keeps every code point, resumes only missing parts, preserves prompt', () async {
    final text = List.generate(18000, (i) => '第$i🎙。\n').join();
    var m = meeting(text);
    var failOnce = true, completed = 0;
    final submitted = StringBuffer();
    final client = MockClient((req) async {
      final body = jsonDecode(utf8.decode(req.bodyBytes));
      final system = body['messages'].first['content'] as String;
      final data = body['messages'].last['content'] as String;
      expect(body['response_format'], isNull);
      expect(data.length + system.length, lessThan(24000));
      if (system == prompt) {
        for (var i = 0; i < completed; i++) {
          expect(data, contains('第 $i 份材料'));
        }
        return reply(document);
      }
      expect(system, contains(jsonEncode(prompt)));
      if (completed == 1 && failOnce) {
        failOnce = false;
        return http.Response('', 500);
      }
      for (final line in const LineSplitter().convert(data).skip(1)) {
        submitted.write(jsonDecode(line.substring(line.indexOf('] ') + 2)));
      }
      return reply('第 ${completed++} 份材料');
    });
    await expectLater(
      run(m, client, endpoint: custom),
      throwsA(isA<ProcessingFailure>()),
    );
    final saved = jsonEncode(m.toJson());
    expect(saved, isNot(contains('example.org')));
    m = Meeting.fromJson(jsonDecode(saved), '/');
    expect(m.markdown, '原正文');
    expect(m.checkpoint['markdownJob']['prompt'], prompt);
    expect(m.checkpoint['markdownJob']['model'], custom.model);
    expect(m.checkpoint['markdownJob']['effort'], custom.effort.name);
    expect(m.checkpoint['markdownJob']['memo'], hasLength(1));
    await run(m, client, endpoint: custom, instructions: '本次不应发送');
    expect(completed, greaterThan(1));
    expect(submitted.toString(), text);
    expect(m.markdown, document);
    expect(m.checkpoint, isEmpty);
  });

  test(
    'a smaller provider window splits only after a context rejection',
    () async {
      final m = meeting('开头${'中间' * 4000}结尾');
      final data = <String>[];
      await run(
        m,
        MockClient((req) async {
          final turns = jsonDecode(utf8.decode(req.bodyBytes))['messages'];
          final input = turns.last['content'] as String;
          if (input.length > 7000) {
            return http.Response(
              '{"error":{"code":"context_length_exceeded"}}',
              400,
            );
          }
          if (turns.first['content'] == prompt) {
            expect(input, contains('分段资料'));
            return reply(document);
          }
          data.add(input);
          return reply('局部材料');
        }),
      );
      expect(data, hasLength(2));
      expect(data.first, contains('开头'));
      expect(data.last, contains('结尾'));
      expect(m.markdown, document);
    },
  );

  test('an interrupted task cannot change destination silently or consume another mode’s checkpoint', () async {
    final m = meeting()
      ..checkpoint = {
        'asrDone': true,
        'agents': {
          'legacy': {'valid': true},
        },
        'textModel': Bailian.textModel,
      };
    final failing = MockClient((_) async => http.Response('', 503));
    await expectLater(run(m, failing), throwsA(isA<ProcessingFailure>()));
    expect(Pipeline.modelsChanged(m, Bailian.asrModel, custom.identity), true);
    var count = 0;
    final success = MockClient((req) async {
      count++;
      return reply(document);
    });
    await expectLater(
      run(m, success, endpoint: custom),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(count, 0);
    await run(m, success, endpoint: custom, approved: true);
    expect(count, 1);
    expect(m.checkpoint['agents']['legacy']['valid'], true);
    expect(m.checkpoint['textModel'], Bailian.textModel);
    expect(m.checkpoint.containsKey('markdownJob'), false);
    Pipeline.resetMinutes(m, MinuteMode.markdown);
    expect(m.checkpoint['agents'], isNotEmpty);
    Pipeline.resetMinutes(m, MinuteMode.structured);
    expect(m.checkpoint, isEmpty);
  });

  test('storage failure rolls back document and history and cached retry incurs no charge', () async {
    final m = meeting()..markdownStale = true;
    var count = 0;
    final client = MockClient((req) async {
      count++;
      return reply(document);
    });
    await expectLater(
      run(
        m,
        client,
        save: () async {
          if (m.progress == 1) throw StateError('storage unavailable');
        },
      ),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(m.markdown, '原正文');
    expect(m.markdownRevisions, isEmpty);
    expect(m.markdownStale, true);
    await run(m, client);
    expect(count, 1);
    expect(m.markdown, document);
    expect(m.markdownStale, false);
    expect(m.markdownRevisions.single['markdown'], '原正文');
  });

  test('rename during generation rejects stale reply, new speaker is part of cache identity', () async {
    final m = meeting();
    await expectLater(
      run(
        m,
        MockClient((req) async {
          m.names['S1'] = '乙';
          return reply('过期正文');
        }),
      ),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(m.markdown, '原正文');
    await run(
      m,
      MockClient((req) async {
        expect(utf8.decode(req.bodyBytes), contains('乙'));
        return reply('最新正文');
      }),
    );
    expect(m.markdown, '最新正文');
  });

  test(
    'Markdown cost depends on prompt and source, external providers excluded',
    () {
      final m = meeting();
      const endpoint = TextEndpoint();
      final normal = Pipeline.markdownEstimate(m, endpoint, prompt)!;
      expect(normal, greaterThan(0));
      expect(
        Pipeline.markdownEstimate(m, endpoint, '资料' * 120),
        greaterThan(normal),
      );
      expect(
        Pipeline.markdownEstimate(meeting('很长' * 100000), endpoint, prompt),
        greaterThan(normal),
      );
      expect(Pipeline.markdownEstimate(m, custom, prompt), isNull);
    },
  );
}
