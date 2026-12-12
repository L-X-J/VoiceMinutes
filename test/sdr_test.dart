import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';

http.Response _answer(Object output) =>
    http.Response.bytes(utf8.encode(jsonEncode({'output': output})), 200);

http.Response _sd(List<String> parts, {String reason = 'stop'}) => _answer({
  'choices': [
    {
      'finish_reason': reason,
      'message': {
        'role': 'assistant',
        'content': [
          for (final s in parts) {'text': s},
        ],
      },
    },
  ],
});

void main() {
  final wav = wav16k(Uint8List(32000 * 4));
  test(
    'Understanding uses native SD prompt and parses labelled seconds only once',
    () async {
      var count = 0;
      final cloud = Bailian(
        'test',
        'llm-12',
        asrModel: Bailian.understandingModel,
        client: MockClient((req) async {
          count++;
          expect(
            req.url.toString(),
            'https://llm-12.cn-beijing.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation',
          );
          expect(req.headers['X-DashScope-SSE'], 'disable');
          expect(req.followRedirects, isFalse);
          final data = jsonDecode(utf8.decode(req.bodyBytes));
          expect(data['model'], 'qwen-audio-3.1-understanding');
          expect(data['parameters'], {
            'sample_rate': 16000,
            'incremental_output': false,
          });
          final message = (data['input']['messages'] as List).single;
          expect(message['role'], 'user');
          expect(message['content'], [
            {'type': 'text', 'text': '请对音频进行说话人分离和语音转写，输出格式为[SPK|时间段]转录文本：'},
            {
              'type': 'input_audio',
              'input_audio': {
                'format': 'wav',
                'data': 'data:audio/wav;base64,${base64Encode(wav)}',
              },
            },
          ]);
          return _sd([
            '[SPK_00|0.12-1.025]预算',
            '确定了吗？\n[Speaker 1|00:01.2–00:02.70]是的。[SPK0|2.75s~4.1s]谢谢。',
          ]);
        }),
      );
      addTearDown(cloud.close);
      expect(cloud.nativeSpeakers, isTrue);
      expect(cloud.maxWindowMs, 600000);
      final turns = await cloud.diarize(wav, 4000);
      expect(turns, [
        {'speaker': 'local0', 'start': 120, 'end': 1025, 'text': '预算确定了吗？'},
        {'speaker': 'local1', 'start': 1200, 'end': 2700, 'text': '是的。'},
        {'speaker': 'local0', 'start': 2750, 'end': 4000, 'text': '谢谢。'},
      ]);
      expect(count, 1);
    },
  );
  test('Understanding retains words with missing metadata and never retries truncated answers', () async {
    var count = 0;
    final cloud = Bailian(
      'test',
      '',
      asrModel: Bailian.understandingModel,
      client: MockClient((_) async {
        return switch (++count) {
          1 => _sd(['没有标记的语句。']),
          2 => _sd(['[SPK1|4-3]时间错误[未知|0-1]未知发言']),
          _ => _sd(['[SPK1|0-1]未完整输出'], reason: 'length'),
        };
      }),
    );
    addTearDown(cloud.close);
    expect((await cloud.diarize(wav, 4000)).single, {
      'start': 0,
      'end': 4000,
      'speaker': 'unknown',
      'text': '没有标记的语句。',
    });
    final bad = await cloud.diarize(wav, 4000);
    expect(bad.map((r) => r['text']), ['时间错误', '未知发言']);
    expect(bad.map((r) => r['speaker']), ['unknown', 'unknown']);
    await expectLater(
      cloud.diarize(wav, 4000),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(count, 3);
  });
  test('Flash defaults to speaker diarization and does not duplicate cumulative output', () async {
    var count = 0;
    final cloud = Bailian(
      'test',
      '',
      client: MockClient((req) async {
        count++;
        final data = jsonDecode(utf8.decode(req.bodyBytes));
        expect(data['model'], 'qwen-audio-3.1-asr-flash');
        expect(data['parameters'], {
          'format': 'wav',
          'sample_rate': '16000',
          'speaker_diarization_enabled': true,
        });
        expect(data['input']['messages'][0]['content'], hasLength(1));
        return _answer({
          'text': '甲乙',
          'sentence': {'text': '乙'},
          'sentences': [
            {'speaker_id': 0, 'begin_time': 20, 'end_time': 2000, 'text': '甲'},
            {'begin_time': 2500, 'end_time': 3900, 'text': '乙'},
          ],
        });
      }),
    );
    addTearDown(cloud.close);
    expect(cloud.maxWindowMs, 300000);
    expect(await cloud.diarize(wav, 4000), [
      {'speaker': 'local0', 'start': 20, 'end': 2000, 'text': '甲'},
      {'speaker': 'unknown', 'start': 2500, 'end': 3900, 'text': '乙'},
    ]);
    await expectLater(
      cloud.diarize(wav, 300001),
      throwsA(isA<ProcessingFailure>()),
    );
    expect(count, 1);
  });
  test('unsupported legacy ASR never bills a replacement model', () async {
    final cloud = Bailian(
      'test',
      '',
      asrModel: Bailian.legacyAsrModel,
      client: MockClient((_) async => fail('unexpected cloud request')),
    );
    addTearDown(cloud.close);
    expect(cloud.nativeSpeakers, isFalse);
    await expectLater(
      cloud.diarize(wav, 4000),
      throwsA(isA<ProcessingFailure>()),
    );
  });

  test(
    'off-thread body preserves long WAV bytes across Base64 chunks',
    () async {
      final longWav = wav16k(
        Uint8List.fromList(List.generate(432002, (i) => i % 251)),
      );
      final cloud = Bailian(
        'test',
        '',
        asrModel: Bailian.understandingModel,
        client: MockClient((req) async {
          final data = jsonDecode(utf8.decode(req.bodyBytes));
          final uri =
              data['input']['messages'][0]['content'][1]['input_audio']['data']
                  as String;
          expect(uri, 'data:audio/wav;base64,${base64Encode(longWav)}');
          return _sd(['[SPK1|0-2]收到']);
        }),
      );
      addTearDown(cloud.close);
      expect(await cloud.transcribe(longWav), '收到');
    },
  );
}
