import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/pipeline.dart';

http.Response _reply(String text) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'choices': [
        {
          'finish_reason': 'stop',
          'message': {'content': text},
        },
      ],
    }),
  ),
  200,
);

Meeting _meeting() =>
    Meeting(id: 'abc', title: 'private_title', dir: 'local', ms: 5000);
Future<Uint8List> _read(int a, int b) async => Uint8List((b - a) * 32);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('WAV is mono PCM16, little-endian, bounded to ten minutes', () {
    final bytes = wav16k(Uint8List(32000));
    final h = ByteData.sublistView(bytes);
    expect(ascii.decode(bytes.sublist(0, 4)), 'RIFF');
    expect(ascii.decode(bytes.sublist(36, 40)), 'data');
    expect(h.getUint32(4, Endian.little), 32036);
    expect(h.getUint32(24, Endian.little), 16000);
    expect(h.getUint32(40, Endian.little), 32000);
    expect(h.getUint16(22, Endian.little), 1);
    expect(h.getUint16(34, Endian.little), 16);
    expect(
      () => wav16k(Uint8List(32000 * 600 + 2)),
      throwsA(isA<ProcessingFailure>()),
    );
  });

  test('Key probe uses only bundled speech and typed workspace', () async {
    var count = 0;
    final client = MockClient((req) async {
      count++;
      expect(req.url.host, 'llm-123.cn-beijing.maas.aliyuncs.com');
      expect(req.headers['authorization'], 'Bearer test');
      final data = jsonDecode(utf8.decode(req.bodyBytes));
      if (count == 1) {
        expect(data['model'], 'qwen-audio-3.1-asr-flash');
        expect(data['parameters']['speaker_diarization_enabled'], isTrue);
        expect(req.body, contains('data:audio/wav;base64,'));
        return _asrOutput({'text': 'Meeting starts at nine.'});
      }
      expect(data['model'], 'qwen-plus');
      expect(data.containsKey('response_format'), isFalse);
      return _reply('同意周五发布。');
    });
    await Pipeline(key: 'test', workspace: 'llm-123', client: client).test();
    expect(count, 2);
    expect(
      () => Bailian('test', 'llm-123.example.net'),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(
      () => Bailian('test\nheader', ''),
      throwsA(isA<ProcessingFailure>()),
    );
  });

  test(
    'No retry on redirects, permission and network failures, no raw errors',
    () async {
      for (final code in [301, 401, 403, 500]) {
        var calls = 0;
        final cloud = Bailian(
          'private-key',
          '',
          client: MockClient((req) async {
            calls++;
            expect(req.followRedirects, false);
            return http.Response(
              'private-key',
              code,
              headers: {'location': 'https://example.org'},
            );
          }),
        );
        try {
          await cloud.probeText();
          fail('unexpected success');
        } on ProcessingFailure catch (e) {
          expect(e.toString(), contains('$code'));
          expect(e.toString(), isNot(contains('private-key')));
        }
        expect(calls, 1);
        cloud.close();
      }
    },
  );

  test(
    'selected native ASR and text model used for probe and Markdown',
    () async {
      for (final asr in [Bailian.asrModel, Bailian.understandingModel]) {
        final m = _meeting();
        var calls = 0;
        var documents = 0;
        final client = MockClient((req) async {
          final body = jsonDecode(utf8.decode(req.bodyBytes));
          expect(req.url.host, 'llm-123.cn-beijing.maas.aliyuncs.com');
          if (body['model'] == asr) {
            calls++;
            expect(
              req.url.path,
              '/api/v1/services/aigc/multimodal-generation/generation',
            );
            expect(req.headers['X-DashScope-SSE'], 'disable');
            final content = body['input']['messages'][0]['content'] as List;
            expect(
              content.last['input_audio']['data'],
              startsWith('data:audio/wav;base64,'),
            );
            if (calls > 1) {
              expect(m.stage, contains('00:05'));
            }
            if (asr == Bailian.understandingModel) {
              expect(content.first['text'], contains('说话人分离'));
              return _asrOutput({
                'choices': [
                  {
                    'finish_reason': 'stop',
                    'message': {
                      'content': [
                        {'text': '[SPK0|0.0-1.5]预算500元'},
                      ],
                    },
                  },
                ],
              });
            }
            expect(body['parameters'], {
              'format': 'wav',
              'sample_rate': '16000',
              'speaker_diarization_enabled': true,
            });
            return _asrOutput({
              'sentence': {'text': '元'},
              'text': '预算500元',
            });
          }
          expect(body['model'], 'qwen-flash');
          expect(req.url.path, '/compatible-mode/v1/chat/completions');
          expect(body['enable_thinking'], isFalse);
          expect(body.containsKey('response_format'), isFalse);
          expect(body['stream'], isTrue);
          expect(body.containsKey('max_tokens'), isFalse);
          if (calls == 1) return _reply('同意周五发布。');
          documents++;
          expect(body['messages'].last['content'], contains('预算500元'));
          return _reply('# 项目进度');
        });
        Pipeline start() => Pipeline(
          key: 'test',
          workspace: 'llm-123',
          asrModel: asr,
          textModel: 'qwen-flash',
          client: client,
        );
        await start().test();
        final stages = <String>[];
        await start().run(
          m,
          read: _read,
          save: () async => stages.add(m.stage),
        );
        expect(calls, 2);
        expect(documents, 1);
        expect(m.markdown, '# 项目进度');
        expect(m.segments.single.raw, '预算500元');
        expect(
          m.segments.single.speaker,
          asr == Bailian.asrModel ? 'unknown' : 'S1',
        );
        expect(stages.every((s) => !s.contains('%')), isTrue);
        expect(stages.last, '纪要已生成');
      }
    },
  );

  test('changing model requires confirmation, invalidates text cache, preserves paid speech', () async {
    final m = _meeting();
    final calls = <String>[];
    Future<void> execute(String model, {bool confirmed = false}) => Pipeline(
      key: 'test',
      textModel: model,
      client: MockClient((req) async {
        final data = jsonDecode(utf8.decode(req.bodyBytes));
        if (data['model'] == Bailian.asrModel) {
          calls.add('asr');
          return _asrOutput({'text': '预算500元'});
        }
        calls.add(model);
        if (model == 'qwen-plus') return http.Response('error', 500);
        return _reply('# 项目进度');
      }),
    ).run(m, read: _read, save: () async {}, allowModelChange: confirmed);
    await expectLater(execute('qwen-plus'), throwsA(isA<ProcessingFailure>()));
    expect(m.checkpoint['asrDone'], true);
    expect(m.checkpoint['markdownJob']['textModel'], 'qwen-plus');
    expect(
      Pipeline.modelsChanged(
        m,
        'qwen-audio-3.1-asr-flash',
        const TextEndpoint(),
      ),
      false,
    );
    expect(
      Pipeline.modelsChanged(
        m,
        Bailian.asrModel,
        const TextEndpoint(model: 'qwen-flash'),
      ),
      true,
    );
    final before = calls.length;
    await expectLater(execute('qwen-flash'), throwsA(isA<ProcessingFailure>()));
    expect(calls.length, before);
    expect(m.checkpoint['markdownJob']['textModel'], 'qwen-plus');
    await execute('qwen-flash', confirmed: true);
    expect(calls.where((e) => e == 'asr'), hasLength(1));
    expect(calls, ['asr', 'qwen-plus', 'qwen-flash']);
    expect(m.checkpoint, isEmpty);
  });

  test(
    'one ASR, optional speaker review, and regeneration share paid speech',
    () async {
      var m = _meeting();
      var reads = 0, speech = 0, markdown = 0;
      final client = MockClient((req) async {
        final body = jsonDecode(utf8.decode(req.bodyBytes));
        if (body['model'] == Bailian.asrModel) {
          speech++;
          expect(m.checkpoint['markdownJob']['prompt'], '首次提示词');
          return _asrOutput({
            'sentences': [
              {
                'begin_time': 0,
                'end_time': 2000,
                'speaker_id': 1,
                'text': '预算是1000元',
              },
            ],
          });
        }
        final system = body['messages'].first['content'] as String;
        expect(body.containsKey('response_format'), isFalse);
        markdown++;
        expect(system, markdown == 1 ? '首次提示词' : '新提示词');
        expect(body.toString(), contains('已核对'));
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'finish_reason': 'stop',
                  'message': {'content': '# 第 $markdown 版'},
                },
              ],
            }),
          ),
          200,
        );
      });
      Future<void> generate({bool review = false}) =>
          Pipeline(key: 'mock', client: client).run(
            m,
            read: (a, b) {
              reads++;
              return _read(a, b);
            },
            stopAfterTranscription: review,
            markdownPrompt: review ? '首次提示词' : '新提示词',
            save: () async {},
          );

      await generate(review: true);
      expect(m.transcriptionComplete, true);
      expect((speech, markdown), (1, 0));
      m = Meeting.fromJson(jsonDecode(jsonEncode(m.toJson())), '/');
      m.names[m.segments.single.speaker] = '已核对';
      await generate();
      expect(m.markdown, '# 第 1 版');
      await generate();
      expect(m.markdown, '# 第 2 版');
      expect(m.markdownStale, false);
      expect(m.markdownRevisions.single['markdown'], '# 第 1 版');
      expect((reads, speech, markdown), (1, 1, 2));
    },
  );

  test('legacy in-flight checkpoint tracks historical default ASR', () async {
    final m = _meeting()..checkpoint['cursor'] = 500;
    expect(
      Pipeline.modelsChanged(m, 'qwen3-asr-flash', const TextEndpoint()),
      false,
    );
    expect(
      Pipeline.modelsChanged(
        m,
        'qwen-audio-3.1-asr-flash',
        const TextEndpoint(),
      ),
      true,
    );
    var invokes = 0;
    final run =
        Pipeline(
          key: 'mock',
          client: MockClient((req) async {
            invokes++;
            return http.Response('', 403);
          }),
        ).run(
          m,
          read: (a, b) async {
            invokes++;
            return _read(a, b);
          },
          save: () async {},
        );
    await expectLater(run, throwsA(isA<ProcessingFailure>()));
    expect(invokes, 0);
    expect(m.checkpoint, {'cursor': 500});
  });

  test('cloud labels preserve speaker zero, unknowns and repeated turns within a window', () async {
    final m = _meeting()..ms = 72000;
    var requests = 0;
    final pipeline = Pipeline(
      key: 'mock',
      asrModel: 'qwen-audio-3.1-asr-flash',
      client: MockClient((req) async {
        final body = jsonDecode(utf8.decode(req.bodyBytes));
        if (body['model'] == Bailian.textModel) {
          return _reply('会议纪要');
        }
        expect(body['parameters']['speaker_diarization_enabled'], true);
        final b64 =
            body['input']['messages'][0]['content'][0]['input_audio']['data']
                as String;
        final size = (base64Decode(b64.split(',').last).length - 44) ~/ 32;
        expect(size, m.ms);
        requests++;
        return _asrOutput({
          'text': '不要重复添加',
          'sentence': {'text': '也不能重复最后一句'},
          'sentences': [
            {'speaker_id': 0, 'begin_time': 0, 'end_time': 3000, 'text': '甲'},
            {
              'speaker_id': 1,
              'begin_time': 3100,
              'end_time': 6100,
              'text': '乙',
            },
            {
              'speaker_id': null,
              'begin_time': 6200,
              'end_time': 6800,
              'text': '未标注',
            },
            {
              'speaker_id': 1,
              'begin_time': 7200,
              'end_time': 8300,
              'text': '短句',
            },
          ],
        });
      }),
    );
    await pipeline.run(m, read: _read, save: () async {});
    expect(requests, 1);
    expect(m.segments.map((s) => s.speaker), ['S1', 'S2', 'unknown', 'S2']);
    expect(m.segments.map((s) => s.raw), ['甲', '乙', '未标注', '短句']);
    expect(m.segments.last.start, 7200);
    expect(m.segments.last.end, 8300);
    expect(m.names.containsKey('unknown'), false);
  });

  test(
    'a late reply never overwrites a changed turn or forces a new ASR job',
    () async {
      final m = _meeting()
        ..checkpoint['asrDone'] = true
        ..segments = [
          Segment(id: 't0', start: 0, end: 2300, speaker: 'S1', raw: '预算1000元'),
        ];
      final sent = Completer<void>();
      final delayed = Completer<http.Response>();
      final p = Pipeline(
        key: 'mock',
        client: MockClient((req) async {
          sent.complete();
          return delayed.future;
        }),
      );
      Future<Uint8List> noAudio(int a, int b) =>
          throw StateError('unexpected audio read');
      final running = p.run(m, read: noAudio, save: () async {});
      await sent.future;
      p.cancel();
      m.segments.single
        ..speaker = 'S2'
        ..text = '调整后预算1000元';
      delayed.complete(_reply('旧稿'));
      await expectLater(running, throwsA(isA<ProcessingFailure>()));
      expect(m.markdown, isEmpty);
      expect(m.transcriptionComplete, isTrue);
      expect(m.segments.single.text, '调整后预算1000元');
      var reads = 0;
      final retry = Pipeline(
        key: 'mock',
        client: MockClient((req) async {
          final body = jsonDecode(utf8.decode(req.bodyBytes));
          expect(body['model'], Bailian.textModel);
          reads++;
          expect(body['messages'].last['content'], contains('S2'));
          expect(body['messages'].last['content'], contains('调整后预算'));
          return _reply('调整后预算');
        }),
      );
      await retry.run(m, read: noAudio, save: () async {});
      expect(reads, 1);
      expect(m.segments.single.speaker, 'S2');
      expect(m.segments.single.text, '调整后预算1000元');
      expect(m.checkpoint, isEmpty);
    },
  );

  test(
    'paid native replies survive interruption and are reused on resume',
    () async {
      var m = _meeting();
      var asr = 0;
      Pipeline start() => Pipeline(
        key: 'mock',
        asrModel: 'qwen-audio-3.1-asr-flash',
        client: MockClient((req) async {
          final body = jsonDecode(utf8.decode(req.bodyBytes));
          if (body['model'] == Bailian.textModel) {
            return _reply('会议纪要');
          }
          asr++;
          return _asrOutput({
            'sentences': [
              {
                'speaker_id': 0,
                'begin_time': 10,
                'end_time': 2700,
                'text': '保存一次',
              },
            ],
          });
        }),
      );
      String saved = '';
      var interrupted = false;
      Future<void> execute() => start().run(
        m,
        read: _read,
        save: () async {
          saved = jsonEncode(m.toJson());
          if (!interrupted && asr == 1 && m.segments.isNotEmpty) {
            interrupted = true;
            throw StateError('interrupted after checkpoint');
          }
        },
      );
      await expectLater(execute(), throwsA(isA<ProcessingFailure>()));
      m = Meeting.fromJson(jsonDecode(saved), '/');
      expect(interrupted, isTrue);
      await execute();
      expect(m.segments.single.speaker, 'S1');
      expect(m.names, isEmpty);
      expect(asr, 1);
      expect(m.segments.single.raw, '保存一次');
      expect(m.checkpoint, isEmpty);
    },
  );

  test('legacy pending segments skip paid audio even after a failed native request', () async {
    var m = _meeting()
      ..checkpoint = {
        'cursor': 0,
        'windowEnd': 5000,
        'pending': [
          {'start': 3000, 'end': 5000, 'speaker': 'S2', 'overlap': false},
        ],
      };
    m.segments.add(
      Segment(id: 't0', start: 0, end: 3000, speaker: 'S1', raw: '已完成'),
    );
    final payloadLengths = <int>[];
    Pipeline start() => Pipeline(
      key: 'mock',
      client: MockClient((req) async {
        final body = jsonDecode(utf8.decode(req.bodyBytes));
        if (body['model'] == Bailian.textModel) {
          return _reply('会议纪要');
        }
        final b64 =
            body['input']['messages'][0]['content'][0]['input_audio']['data']
                as String;
        payloadLengths.add(base64Decode(b64.split(',').last).length);
        if (payloadLengths.length == 1) return http.Response('denied', 403);
        return _asrOutput({'text': '剩余部分'});
      }),
    );
    expect(
      Pipeline.modelsChanged(m, Bailian.asrModel, const TextEndpoint()),
      isTrue,
    );
    String saved = '';
    await expectLater(
      start().run(
        m,
        read: _read,
        save: () async {
          saved = jsonEncode(m.toJson());
        },
        allowModelChange: true,
      ),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(payloadLengths, [2000 * 32 + 44]);
    m = Meeting.fromJson(jsonDecode(saved), '/');
    await start().run(m, read: _read, save: () async {});
    expect(payloadLengths, [2000 * 32 + 44, 2000 * 32 + 44]);
    expect(m.segments.map((s) => s.raw), ['已完成', '剩余部分']);
    expect(m.segments.last.start, 3000);
  });

  test(
    'legacy checkpoint with no pending spans skips the completed window',
    () async {
      final m = _meeting()
        ..checkpoint = {'cursor': 0, 'windowEnd': 5000, 'pending': []};
      m.segments.add(
        Segment(
          id: 't0',
          start: 0,
          end: 5000,
          speaker: 'S1',
          raw: '全部完成',
          text: '全部完成',
        ),
      );
      final requests = <String>[];
      await Pipeline(
        key: 'mock',
        client: MockClient((req) async {
          final body = jsonDecode(utf8.decode(req.bodyBytes));
          requests.add(body['model']);
          return _reply('会议纪要');
        }),
      ).run(
        m,
        read: (_, _) => throw StateError('all audio already processed'),
        save: () async {},
        allowModelChange: true,
      );
      expect(requests, isNotEmpty);
      expect(requests, everyElement(Bailian.textModel));
      expect(m.segments.single.raw, '全部完成');
    },
  );

  test('Edited transcript bypasses ASR and survives generation', () async {
    final m = _meeting();
    for (var i = 0; i < 130; i++) {
      m.segments.add(
        Segment(
          id: 't$i',
          speaker: 'S1',
          start: i,
          end: i + 1,
          raw: '原话',
          text: '手动校对后的文本',
        ),
      );
    }
    var calls = 0;
    final pipe = Pipeline(
      key: 'key',
      client: MockClient((req) async {
        calls++;
        final data = jsonDecode(utf8.decode(req.bodyBytes));
        expect(data['model'], 'qwen-plus');
        return _reply('会议纪要');
      }),
    );
    await pipe.run(
      m,
      read: (_, _) => throw StateError('unexpected'),
      save: () async {},
    );
    expect(m.segments.first.text, '手动校对后的文本');
    expect(calls, 1);
  });
  test(
    'five minutes of flash ASR use one request and bounded PCM reads',
    () async {
      final m = _meeting()..ms = 300000;
      var requests = 0;
      final cloud = MockClient.streaming((req, stream) async {
        if (req.url.path.startsWith('/api/v1/')) {
          requests++;
          expect(req.contentLength, lessThan(13 * 1024 * 1024));
          await stream.drain<void>();
          return _streamed(_asrOutput({'text': '预算500元'}));
        }
        return _minutesReply(stream);
      });
      var previous = 0.0;
      var furthest = 0;
      final pcm = Uint8List(60000 * 32);
      await Pipeline(
        key: 'mock',
        asrModel: Bailian.asrModel,
        client: cloud,
      ).run(
        m,
        read: (from, to) async {
          expect(to - from, inInclusiveRange(1, 60000));
          expect(to, lessThanOrEqualTo(m.ms));
          expect(from, furthest);
          furthest = to;
          return Uint8List.sublistView(pcm, 0, (to - from) * 32);
        },
        save: () async {
          expect(m.progress, greaterThanOrEqualTo(previous));
          previous = m.progress;
        },
      );
      expect(furthest, m.ms);
      expect(requests, 1);
      expect(m.progress, 1);
      expect(m.checkpoint, isEmpty);
    },
  );

  test('Android Filetrans switches to AAC at five minutes and still sends one file', () async {
    final bridge =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('vm/audio');
    int encodes = 0;
    bridge.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'closeAac') return null;
      expect(call.method, 'encodeAac');
      encodes++;
      return Uint8List(180000);
    });
    addTearDown(() => bridge.setMockMethodCallHandler(channel, null));
    for (final ms in [299999, 300000, 1200000]) {
      encodes = 0;
      final m = _meeting()..ms = ms;
      final service = _FileTransService();
      await Pipeline(
        key: 'mock',
        asrModel: Bailian.fileModel,
        client: service.client(),
      ).run(m, read: _read, save: () async {}, compressLongAudio: true);
      expect(service.steps, ['policy', 'upload', 'submit', 'poll', 'result']);
      expect(encodes, ms < 300000 ? 0 : ms ~/ 30000);
      expect(service.extension, ms < 300000 ? 'wav' : 'aac');
    }
  });

  test(
    'Android compresses one hour in one session and sends one AAC task',
    () async {
      final m = _meeting()..ms = 3600000;
      final service = _FileTransService();
      final bridge =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('vm/audio');
      var frames = 0;
      var closed = 0;
      bridge.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'closeAac') {
          closed++;
          return null;
        }
        expect(call.method, 'encodeAac');
        expect(call.arguments['first'], frames == 0);
        expect(call.arguments['last'], frames == 119);
        expect((call.arguments['pcm'] as Uint8List).length, 30000 * 32);
        frames++;
        return Uint8List(180000);
      });
      addTearDown(() => bridge.setMockMethodCallHandler(channel, null));
      var high = 0.0;
      Future<void> progress() async {
        expect(m.progress, greaterThanOrEqualTo(high), reason: m.stage);
        high = m.progress;
      }

      await Pipeline(
        key: 'mock',
        asrModel: Bailian.fileModel,
        client: service.client(),
      ).run(
        m,
        read: _read,
        save: progress,
        refresh: progress,
        compressLongAudio: true,
      );
      expect(frames, 120);
      expect(closed, 1);
      expect(service.steps, ['policy', 'upload', 'submit', 'poll', 'result']);
      expect(service.uploaded, inInclusiveRange(21600000, 21665536));
      expect(service.extension, 'aac');
      expect(m.segments.last.speaker, m.segments.first.speaker);
      expect(m.progress, 1);
    },
  );

  test('one hour is uploaded once, then a persisted task resumes and preserves a speaker after a 50 minute gap', () async {
    var m = _meeting()..ms = 3600000;
    final service = _FileTransService();
    var readUntil = 0;
    final pcm = Uint8List(60000 * 32);
    String? saved;
    final pipeline = Pipeline(
      key: 'mock',
      asrModel: Bailian.fileModel,
      client: service.client(),
    );
    await expectLater(
      pipeline.run(
        m,
        read: (from, to) async {
          expect(from, readUntil);
          expect(to - from, inInclusiveRange(1, 60000));
          readUntil = to;
          return Uint8List.sublistView(pcm, 0, (to - from) * 32);
        },
        save: () async {
          if (m.checkpoint['taskId'] != null) {
            saved = jsonEncode(m.toJson());
            throw StateError('app stopped immediately after task ID persisted');
          }
        },
      ),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(service.steps, ['policy', 'upload', 'submit']);
    expect(readUntil, m.ms);
    final wavBytes = m.ms * 32 + 44;
    expect(service.uploaded, inInclusiveRange(wavBytes, wavBytes + 65536));
    expect(saved, isNotNull);
    expect(saved, isNot(contains('oss://')));
    expect(saved, isNot(contains('upload-policy')));
    m = Meeting.fromJson(jsonDecode(saved!), '/');
    expect(m.checkpoint['taskId'], _FileTransService.taskId);
    await service.resume(m);
    expect(service.steps, ['policy', 'upload', 'submit', 'poll', 'result']);
    expect(m.segments, hasLength(3));
    final first = m.segments.first, last = m.segments.last;
    expect(first.speaker, isNot('unknown'));
    expect(first.speaker, isNot(m.segments[1].speaker));
    expect(last.speaker, first.speaker);
    expect(last.start - first.end, greaterThanOrEqualTo(50 * 60000));
    expect(last.raw, '补充一下预算');
    expect(m.segments.map((s) => s.id).toSet(), hasLength(3));
    expect(m.progress, 1);
    expect(m.checkpoint, isEmpty);
  });

  test('saved FileTrans task at exactly two hours resumes without reading the local recording', () async {
    final m = _meeting()
      ..ms = 7200000
      ..checkpoint = {
        'asrModel': Bailian.fileModel,
        'textModel': Bailian.textModel,
        'taskId': _FileTransService.taskId,
      };
    final service = _FileTransService();
    await service.resume(m);
    expect(service.steps, ['poll', 'result']);
    expect(m.checkpoint, isEmpty);
    expect(m.progress, 1);
  });

  test(
    'overlong recordings fail before any local reads, uploads or model calls',
    () async {
      for (final (model, duration) in [
        (Bailian.asrModel, 3600000),
        (Bailian.understandingModel, 3600000),
        (Bailian.fileModel, 7200001),
      ]) {
        final m = _meeting()..ms = duration;
        var reads = 0, requests = 0;
        final cloud = MockClient((req) async {
          requests++;
          return http.Response('unexpected', 400);
        });
        final pipeline = Pipeline(key: 'mock', asrModel: model, client: cloud);
        await expectLater(
          pipeline.run(
            m,
            read: (a, b) async {
              reads++;
              return Uint8List(0);
            },
            save: () async {},
          ),
          throwsA(isA<ProcessingFailure>()),
        );
        expect(reads, 0, reason: model);
        expect(requests, 0, reason: model);
        expect(m.segments, isEmpty);
      }
    },
  );
  test('429 is retried once, cancellation stops further calls', () async {
    var count = 0;
    final cloud = Bailian(
      'mock',
      '',
      client: MockClient((req) async {
        count++;
        return http.Response('', 429, headers: {'retry-after': '0'});
      }),
    );
    await expectLater(cloud.probeText(), throwsA(isA<ProcessingFailure>()));
    expect(count, 2);
    cloud.close();
    await expectLater(cloud.probeText(), throwsA(isA<ProcessingFailure>()));
    expect(count, 2);
  });
}

http.Response _asrOutput(Map<String, dynamic> output) =>
    http.Response.bytes(utf8.encode(jsonEncode({'output': output})), 200);

http.StreamedResponse _streamed(http.Response res) => http.StreamedResponse(
  Stream.value(res.bodyBytes),
  res.statusCode,
  headers: res.headers,
);
Future<http.StreamedResponse> _minutesReply(http.ByteStream stream) async {
  final data = jsonDecode(utf8.decode(await stream.toBytes()));
  expect(data['model'], Bailian.textModel);
  return _streamed(_reply('会议纪要'));
}

/// This fixture retains only byte counts, never an hour of PCM or multipart data.
class _FileTransService {
  static const taskId = 'aabbccdd-8888-4444-9999-0123456789ab';
  static const uploadHost = 'dashscope-file.oss-cn-beijing.aliyuncs.com';
  static const resultsHost = 'dashscope-result-bj.oss-cn-beijing.aliyuncs.com';
  final steps = <String>[];
  int uploaded = 0;
  String? extension;

  Future<void> resume(Meeting m) =>
      Pipeline(key: 'mock', asrModel: Bailian.fileModel, client: client()).run(
        m,
        read: (_, _) => throw StateError('resume attempted a second upload'),
        save: () async {},
      );

  http.StreamedResponse _json(Map<String, dynamic> data) => _streamed(
    http.Response.bytes(
      utf8.encode(jsonEncode(data)),
      200,
      headers: {'content-type': 'application/json'},
    ),
  );

  http.Client client() => MockClient.streaming((req, stream) async {
    if (req.url.host == uploadHost) {
      steps.add('upload');
      expect(req.method, 'POST');
      expect(req.headers['Authorization'], isNull);
      await for (final part in stream) {
        uploaded += part.length;
      }
      return _streamed(http.Response('', 200));
    }
    if (req.url.host == resultsHost) {
      steps.add('result');
      expect(req.method, 'GET');
      expect(req.headers['Authorization'], isNull);
      return _json({
        'transcripts': [
          {
            'channel_id': 0,
            'sentences': [
              {
                'begin_time': 0,
                'end_time': 3000,
                'speaker_id': 0,
                'text': '预算500元',
              },
              {
                'begin_time': 3250,
                'end_time': 5000,
                'speaker_id': 1,
                'text': '我来跟进，周五给答复。',
              },
              {
                'begin_time': 3010000,
                'end_time': 3012000,
                'speaker_id': 0,
                'text': '补充一下预算',
              },
            ],
          },
        ],
      });
    }
    switch (req.url.path) {
      case '/api/v1/uploads':
        steps.add('policy');
        expect(req.url.queryParameters['model'], Bailian.fileModel);
        return _json({
          'data': {
            'upload_host': 'https://$uploadHost',
            'upload_dir': 'test/abc',
            'signature': 'test-signature',
            'policy': 'upload-policy',
            'oss_access_key_id': 'test-access',
            'x_oss_object_acl': 'private',
            'x_oss_forbid_overwrite': 'true',
          },
        });
      case '/api/v1/services/audio/asr/transcription':
        steps.add('submit');
        final data = jsonDecode(utf8.decode(await stream.toBytes()));
        expect(data['model'], Bailian.fileModel);
        expect(data['parameters']['diarization_enabled'], isTrue);
        extension = (data['input']['file_urls'].single as String)
            .split('.')
            .last;
        expect(
          (data['input']['file_urls'] as List).single,
          startsWith('oss://test/abc/'),
        );
        return _json({
          'output': {'task_id': taskId, 'task_status': 'PENDING'},
        });
      case '/api/v1/tasks/$taskId':
        steps.add('poll');
        return _json({
          'output': {
            'task_id': taskId,
            'task_status': 'SUCCEEDED',
            'results': [
              {
                'subtask_status': 'SUCCEEDED',
                'transcription_url': 'https://$resultsHost/file.json',
              },
            ],
          },
        });
      case '/compatible-mode/v1/chat/completions':
        return _minutesReply(stream);
      default:
        steps.add(req.url.path);
        return _streamed(http.Response('unexpected', 400));
    }
  });
}
