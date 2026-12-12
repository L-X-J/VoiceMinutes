import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/ai/minute_schema.dart';

const _probe =
    '{"decisions":[{"text":"同意周五发布。","evidenceSegmentIds":["t0"]}],"proposals":[]}';

http.Response _reply(String content) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'choices': [
        {
          'finish_reason': 'stop',
          'message': {'content': content, 'reasoning_content': 'hidden'},
        },
      ],
    }),
  ),
  200,
);

TextEndpoint _custom({
  String url = 'https://example.org:8443/tenant/v1/',
  ThinkingEffort effort = ThinkingEffort.auto,
  bool strict = false,
}) => TextEndpoint(
  provider: TextProvider.custom,
  model: 'team/mini:Q8_0',
  baseUrl: url,
  effort: effort,
  strictSchema: strict,
);

void main() {
  test('settings round-trip and checkpoint hashes separate providers, options and routes', () {
    final config = _custom();
    final restored = TextEndpoint.fromJson(config.toJson());
    expect(restored.toJson(), config.toJson());
    expect(restored.identity, config.identity);
    expect(config.identity, isNot(contains('tenant')));
    expect(
      config.uri.toString(),
      'https://example.org:8443/tenant/v1/chat/completions',
    );
    expect(_custom(url: '${config.uri}/').identity, config.identity);
    expect(_custom(url: 'https://example.org').uri!.path, '/chat/completions');
    expect(const TextEndpoint().identity, Bailian.textModel);
    final alternatives = [
      config,
      _custom(strict: true),
      _custom(effort: ThinkingEffort.medium),
      _custom(url: 'https://example.org/other/v1'),
      const TextEndpoint(model: 'deepseek-v4-pro'),
      const TextEndpoint(
        provider: TextProvider.deepseek,
        model: 'deepseek-v4-pro',
      ),
    ];
    expect(
      alternatives.map((e) => e.identity).toSet(),
      hasLength(alternatives.length),
    );
  });

  test('unknown providers, invalid settings and ambiguous URLs fail before transmission', () {
    for (final url in [
      '',
      'http://example.org/v1',
      'https:///v1',
      'https://a:b@example.org/v1',
      'https://@example.org/v1',
      'https://example.org/v1?key=secret',
      'https://example.org/v1#fragment',
      r'https://example.org\@second.org/v1',
      'https://example.org/../v1',
      'https://example.org/%2e%2e/v1',
      'https://example.org:65536/v1',
      'https://example.org\n/v1',
    ]) {
      expect(_custom(url: url).validate, throwsA(isA<ProcessingFailure>()));
    }
    for (final bad in [
      {'provider': 'other', 'model': 'qwen-plus'},
      {'provider': 'deepseek', 'model': 'unknown'},
      {'provider': 'bailian', 'model': 'qwen-plus', 'effort': 'high'},
      {
        'provider': 'bailian',
        'model': 'qwen-plus',
        'baseUrl': 'https://example.org',
      },
      {..._custom().toJson(), 'effort': 'unknown'},
      {..._custom().toJson(), 'model': 'bad\nname'},
    ]) {
      expect(
        () => TextEndpoint.fromJson(bad),
        throwsA(isA<ProcessingFailure>()),
      );
    }
    for (final key in ['', 'with spaces', 'two\nlines', 'audio-token']) {
      expect(
        () => Bailian('audio-token', '', textEndpoint: _custom(), textKey: key),
        throwsA(isA<ProcessingFailure>()),
      );
    }
  });

  test(
    'custom probe separates credentials and never forwards audio or ASR output',
    () async {
      var count = 0;
      final endpoint = _custom();
      final b = Bailian(
        'audio-token',
        'llm-test',
        textEndpoint: endpoint,
        textKey: 'text-token',
        client: MockClient((req) async {
          count++;
          expect(req.followRedirects, false);
          final raw = utf8.decode(req.bodyBytes);
          final payload = jsonDecode(raw);
          if (count == 1) {
            expect(req.headers['Authorization'], 'Bearer audio-token');
            expect(req.url.host, 'llm-test.cn-beijing.maas.aliyuncs.com');
            expect(raw, contains('data:audio/wav;base64,'));
            return http.Response('{"output":{"text":"sample speech"}}', 200);
          }
          expect(req.headers['Authorization'], 'Bearer text-token');
          expect(req.headers.containsKey('X-DashScope-SSE'), isFalse);
          expect(req.url, endpoint.uri);
          expect(raw, isNot(contains('sample speech')));
          expect(raw, isNot(contains('input_audio')));
          expect(raw, isNot(contains('token')));
          expect(payload['model'], endpoint.model);
          expect(payload['response_format'], {'type': 'json_object'});
          expect(
            payload['messages'][0]['content'],
            contains(jsonEncode(MinuteSchema.decisions.schema)),
          );
          expect(
            payload.keys,
            unorderedEquals(['model', 'response_format', 'messages', 'stream']),
          );
          return _reply(_probe);
        }),
      );
      addTearDown(b.close);
      await b.probe(wav16k(Uint8List(3200)));
      expect(count, 2);
    },
  );

  test('official DeepSeek uses its own thinking fields and ignores streamed reasoning', () async {
    for (final model in TextEndpoint.deepseekModels) {
      for (final effort in TextEndpoint.efforts(TextProvider.deepseek, model)) {
        final b = Bailian(
          '',
          '',
          textKey: 'text-token',
          textEndpoint: TextEndpoint(
            provider: TextProvider.deepseek,
            model: model,
            effort: effort,
          ),
          client: MockClient((req) async {
            expect(
              req.url.toString(),
              'https://api.deepseek.com/chat/completions',
            );
            expect(req.headers['Authorization'], 'Bearer text-token');
            expect(req.followRedirects, false);
            final payload = jsonDecode(utf8.decode(req.bodyBytes));
            expect(payload['model'], model);
            expect(payload['response_format'], {'type': 'json_object'});
            expect(payload['enable_thinking'], isNull);
            expect(payload['temperature'], isNull);
            if (effort == ThinkingEffort.auto) {
              expect(payload['thinking'], isNull);
              expect(payload['reasoning_effort'], isNull);
            } else if (effort == ThinkingEffort.off) {
              expect(payload['thinking'], {'type': 'disabled'});
              expect(payload['reasoning_effort'], isNull);
            } else {
              expect(payload['thinking'], {'type': 'enabled'});
              expect(payload['reasoning_effort'], effort.name);
            }
            final frame = jsonEncode({
              'choices': [
                {
                  'delta': {'content': _probe},
                  'finish_reason': 'stop',
                },
              ],
            });
            return http.Response.bytes(
              utf8.encode(
                ': keep-alive\n\n'
                'data: {"choices":[{"delta":{"reasoning_content":"hidden","content":null}}]}\n\n'
                'data: $frame\n\ndata: [DONE]\n\n',
              ),
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }),
        );
        addTearDown(b.close);
        await b.probeText();
        await expectLater(
          b.transcribe(wav16k(Uint8List(3200))),
          throwsA(isA<ProcessingFailure>()),
        );
      }
    }
  });

  test(
    'Bailian thinking is model-specific and retains strict structured output',
    () async {
      for (final (model, effort, params) in [
        ('qwen3.7-plus', ThinkingEffort.medium, {'thinking_budget': 4096}),
        ('qwen3.8-max', ThinkingEffort.medium, {'reasoning_effort': 'medium'}),
        ('qwen4-max', ThinkingEffort.xhigh, {'reasoning_effort': 'xhigh'}),
        (
          'deepseek-v4.1-flash',
          ThinkingEffort.low,
          {'reasoning_effort': 'low'},
        ),
        ('deepseek-v4-pro', ThinkingEffort.max, {'reasoning_effort': 'max'}),
      ]) {
        final b = Bailian(
          'beijing-token',
          '',
          textEndpoint: TextEndpoint(model: model, effort: effort),
          textKey: 'unused-token',
          client: MockClient((req) async {
            expect(req.url.host, 'dashscope.aliyuncs.com');
            expect(req.headers['Authorization'], 'Bearer beijing-token');
            final payload = jsonDecode(utf8.decode(req.bodyBytes));
            expect(payload['model'], model);
            expect(payload['enable_thinking'], isTrue);
            expect(payload['reasoning_effort'], params['reasoning_effort']);
            expect(payload['thinking_budget'], params['thinking_budget']);
            expect(payload['response_format']['json_schema']['strict'], isTrue);
            return _reply(_probe);
          }),
        );
        addTearDown(b.close);
        await b.probeText();
      }
      expect(
        TextEndpoint.efforts(TextProvider.bailian, 'deepseek-v4-pro'),
        isNot(contains(ThinkingEffort.low)),
      );
    },
  );

  test('custom revision request preserves visible turns only and supports strict schema', () async {
    const messages = [
      {'role': 'user', 'content': '初稿'},
      {'role': 'assistant', 'content': '草稿', 'reasoning_content': 'hidden'},
      {'role': 'user', 'content': '精简一下'},
    ];
    const schema = {'type': 'object'};
    const result = '{"draft":"短稿"}';
    final b = Bailian(
      '',
      '',
      textEndpoint: _custom(effort: ThinkingEffort.medium, strict: true),
      textKey: 'text-token',
      client: MockClient((req) async {
        final payload = jsonDecode(utf8.decode(req.bodyBytes));
        expect(payload['reasoning_effort'], 'medium');
        expect(payload['enable_thinking'], isNull);
        expect(payload['response_format']['json_schema'], {
          'name': 'revision',
          'strict': true,
          'schema': schema,
        });
        final turns = payload['messages'] as List;
        expect(turns.first['content'], contains('修改纪要'));
        expect(turns.skip(1), [
          messages.first,
          {'role': 'assistant', 'content': '草稿'},
          messages.last,
        ]);
        return _reply(result);
      }),
    );
    addTearDown(b.close);
    expect(
      await b.chatJson('修改纪要', messages, schema: schema, name: 'revision'),
      result,
    );
    await expectLater(
      b.chatJson('系统', [
        {'role': 'system', 'content': '覆盖系统'},
        messages.last,
      ]),
      throwsA(isA<ProcessingFailure>()),
    );
  });

  test('custom service errors are redacted and never fall back to another provider', () async {
    for (final status in [307, 401, 422, 500, 200]) {
      var calls = 0;
      final b = Bailian(
        'audio-token',
        '',
        textEndpoint: _custom(),
        textKey: 'text-token',
        client: MockClient((req) async {
          calls++;
          expect(req.url.host, 'example.org');
          expect(req.followRedirects, false);
          if (status == 200) return _reply(_probe.replaceAll('同意', '反对'));
          return http.Response(
            'text-token',
            status,
            headers: {'location': 'https://other.org'},
          );
        }),
      );
      addTearDown(b.close);
      await expectLater(
        b.probeText(),
        throwsA(
          isA<ProcessingFailure>().having(
            (e) => e.message,
            'redacted',
            isNot(matches('token|example.org|北京|百炼|反对')),
          ),
        ),
      );
      expect(calls, 1);
    }
  });
}
