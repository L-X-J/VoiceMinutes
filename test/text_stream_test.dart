import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/ai/catalog.dart';

String _event(String s, {String? reason, bool thinking = false}) {
  final payload = {
    'choices': [
      {
        'delta': {(thinking ? 'reasoning_content' : 'content'): s},
        'finish_reason': reason,
      },
    ],
  };
  return 'data: ${jsonEncode(payload)}\r\n\r\n';
}

const _end = 'data: [DONE]\n\n';
const _ok =
    '{"decisions":[{"text":"同意周五发布。","evidenceSegmentIds":["t0"]}],"proposals":[]}';
const _sse = {'content-type': 'text/event-stream; charset=utf-8'};

void main() {
  test('each supported model probes the actual citation schema with split UTF-8 SSE', () async {
    final models = ModelCatalog.offline().text;
    expect(models, containsAll(['qwen-plus', 'qwen4-max']));
    for (final id in models) {
      final client = MockClient.streaming((request, body) async {
        final data = jsonDecode(utf8.decode(await body.toBytes()));
        expect(data['stream'], true);
        expect(data['enable_thinking'], false);
        expect(data['model'], id);
        expect(data.containsKey('max_tokens'), false);
        final fmt = data['response_format'];
        expect(fmt['type'], 'json_schema');
        final spec = fmt['json_schema'];
        expect(spec['strict'], true);
        expect(spec['name'], 'meeting_decisions');
        final schema = spec['schema'];
        expect(schema['required'], ['decisions', 'proposals']);
        expect(
          schema['properties']['decisions']['items']['required'],
          contains('evidenceSegmentIds'),
        );
        expect(request.followRedirects, false);
        final bytes = utf8.encode(
          ': heartbeat\r\n\r\n${_event('secret', thinking: true)}${_event(_ok.substring(0, 19))}${_event(_ok.substring(19), reason: 'stop')}data: {"choices":[]}\n\n$_end',
        );
        return http.StreamedResponse(
          Stream.fromIterable(bytes.map((b) => [b])),
          200,
          headers: _sse,
        );
      });
      final b = Bailian('test-key', '', client: client, textModel: id);
      await b.probeText();
      b.close();
    }
  });
  test(
    'a valid prefix never confirms interrupted, refused or truncated streams',
    () async {
      for (final input in [
        _event(_ok) + _end,
        _event(_ok, reason: 'stop'),
        _event(_ok, reason: 'content_filter') + _end,
        _event(_ok, reason: 'length') + _end,
        'data: {"error":{"message":"private"}}\n\n$_end',
        _event(_ok.replaceAll('t0', 'bad'), reason: 'stop') + _end,
      ]) {
        var calls = 0;
        final b = Bailian(
          'test-key',
          '',
          client: MockClient((req) async {
            calls++;
            return http.Response.bytes(utf8.encode(input), 200, headers: _sse);
          }),
        );
        await expectLater(
          b.probeText(),
          throwsA(
            isA<ProcessingFailure>().having(
              (e) => e.message,
              'redaction',
              isNot(contains('private')),
            ),
          ),
        );
        expect(calls, 1);
        b.close();
      }
    },
  );
  test(
    'SSE inactivity deadline resets on incoming data, not entire task duration',
    () async {
      final b = Bailian(
        'test-key',
        '',
        textIdleTimeout: const Duration(milliseconds: 300),
        client: MockClient.streaming((request, body) async {
          Stream<List<int>> slow() async* {
            for (var i = 0; i < 4; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 120));
              yield utf8.encode(_event(_ok.substring(i * 10, (i + 1) * 10)));
            }
            yield utf8.encode(_event(_ok.substring(40), reason: 'stop') + _end);
          }

          return http.StreamedResponse(slow(), 200, headers: _sse);
        }),
      );
      await b.probeText();
      b.close();
    },
  );
  test('stalled text stream aborts without resubmission', () async {
    final stalled = StreamController<List<int>>();
    var calls = 0;
    late Future<void> abort;
    final b = Bailian(
      'test-key',
      '',
      textIdleTimeout: const Duration(milliseconds: 40),
      client: MockClient.streaming((req, body) async {
        calls++;
        abort = (req as http.Abortable).abortTrigger!;
        return http.StreamedResponse(stalled.stream, 200, headers: _sse);
      }),
    );
    await expectLater(
      b.probeText(),
      throwsA(
        isA<ProcessingFailure>().having(
          (e) => e.message,
          'message',
          contains('超时'),
        ),
      ),
    );
    await abort.timeout(const Duration(seconds: 1));
    expect(calls, 1);
    b.close();
    await stalled.close();
  });
  test('non stream fallback treats finish_reason length as a bounded repair case', () async {
    final b = Bailian(
      'test-key',
      '',
      client: MockClient(
        (req) async => http.Response(
          '{"choices":[{"finish_reason":"length","message":{"content":"{}"}}]}',
          200,
        ),
      ),
    );
    await expectLater(b.probeText(), throwsA(isA<OutputTruncated>()));
    b.close();
  });
}
