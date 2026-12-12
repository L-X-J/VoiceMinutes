import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/ai/catalog.dart';

http.Response _ok(Object body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

void main() {
  test(
    'only speaker-labeled cloud models are offered with token-based pricing',
    () {
      final catalog = ModelCatalog.offline();
      expect(ModelCatalog.defaultAsr, 'qwen-audio-3.1-asr-flash-filetrans');
      expect(catalog.asr.first, ModelCatalog.defaultAsr);
      expect(
        ModelCatalog.combinedPerMinute(
          ModelCatalog.defaultAsr,
          ModelCatalog.defaultText,
        ),
        closeTo(.004061, 1e-8),
      );
      expect(catalog.asr, [
        'qwen-audio-3.1-asr-flash-filetrans',
        'qwen-audio-3.1-understanding',
        'qwen-audio-3.1-asr-flash',
      ]);
      for (final old in [
        'qwen3-asr-flash',
        'qwen-audio-3.0-asr-flash',
        'qwen-audio-3.0-asr-flash-filetrans',
      ]) {
        expect(ModelCatalog.isAsr(old), isFalse);
        expect(ModelCatalog.maxAudioMinutes(old), 0);
        expect(ModelCatalog.perMinute(old), isNull);
      }
      for (final id in [...catalog.asr, ...catalog.text]) {
        expect(ModelCatalog.perMinute(id), isPositive);
      }
      expect(
        ModelCatalog.perMinute(ModelCatalog.understandingAsr),
        closeTo(.005697, 1e-8),
      );
      expect(
        ModelCatalog.perMinute('qwen-audio-3.1-asr-flash'),
        closeTo(.001461, 1e-8),
      );
      expect(
        ModelCatalog.combinedPerMinute(ModelCatalog.flashAsr, 'qwen-plus'),
        closeTo(.004061, 1e-8),
      );
      expect(
        ModelCatalog.combinedPerMinute(
          ModelCatalog.understandingAsr,
          'qwen-plus-2025-10-30',
        ),
        isNull,
      );
      expect(ModelCatalog.price('unknown'), contains('暂无'));
      expect(ModelCatalog.maxAudioMinutes(ModelCatalog.defaultAsr), 120);
      expect(ModelCatalog.maxAudioMinutes(ModelCatalog.understandingAsr), 10);
      expect(ModelCatalog.maxAudioMinutes(ModelCatalog.flashAsr), 5);
      expect(ModelCatalog.maxAudioMinutes(ModelCatalog.defaultText), 0);
      expect(
        ModelCatalog.perMinute(ModelCatalog.filetransAsr),
        closeTo(.001461, 1e-8),
      );
      expect(
        ModelCatalog.combinedPerMinute(
          ModelCatalog.understandingAsr,
          'qwen-plus',
        ),
        closeTo(.008297, 1e-8),
      );
    },
  );

  test('paginates DashScope, rejects incompatible services, validates metadata and handles zero distinctly', () async {
    var pages = 0;
    final client = MockClient((r) async {
      expect(r.method, 'GET');
      expect(r.url.host, 'llm-test.cn-beijing.maas.aliyuncs.com');
      expect(r.url.path, '/api/v1/models');
      expect(r.headers['Authorization'], 'Bearer sample');
      expect(r.followRedirects, isFalse);
      expect(r.url.queryParametersAll, isNot(contains('capabilities')));
      expect(r.url.queryParameters['language'], 'zh-CN');
      expect(r.url.queryParameters['supports'], 'inference');
      expect(r.url.queryParameters['page_no'], '${++pages}');
      final models = pages == 1
          ? [
              {
                'model': 'qwen3-asr-flash',
                'capabilities': ['ASR'],
              },
              {'model': 'qwen3-asr-flash-filetrans'},
              {
                'model': 'qwen-audio-3.1-asr-flash-filetrans',
                'capabilities': ['ASR'],
              },
              {'model': 'qwen3-asr-flash-realtime'},
              {'model': 'qwen-audio-3.1-asr-flash-streaming'},
              {
                'model': 'qwen-audio-3.1-asr-flash',
                'capabilities': ['ASR'],
              },
              {
                'model': 'qwen4-max',
                'capabilities': ['TR'],
              },
              {
                'model': 'qwen-max',
                'inference_metadata': {
                  'response_modality': ['Image'],
                },
              },
              {
                'model': 'qwen-plus',
                'inference_offline_info': {'offline_time': '2020-01-01'},
              },
              {'model': 'qwen3.7-max-2026-05-17'},
              {'model': 'qwen3.5-plus-preview'},
              {'model': 'qwen4-plus'},
              {'model': 'qwen-plus-2025-12-01'},
              {'model': 'qwen3.6-plus'},
              {'model': 'qwen3.5-flash'},
              {'model': 'text-embedding-v4'},
              {'model': 'qwen3-vl-plus'},
            ]
          : [
              {
                'model': 'qwen-plus-latest',
                'capabilities': ['TG', 'VU'],
                'prices': [
                  {'range_name': '32k<Input<=128k', 'prices': []},
                  {
                    'range_name': 'Default',
                    'prices': [
                      {
                        'type': 'input_token',
                        'price': '0',
                        'price_unit': '每百万 tokens',
                        'time_band': 'standard',
                      },
                      {
                        'type': 'output_token',
                        'price': '0',
                        'price_unit': '每百万tokens',
                        'time_band': 'standard',
                      },
                    ],
                  },
                ],
              },
              {
                'model': 'qwen-audio-3.1-understanding',
                'capabilities': ['Multimodal-Omni'],
              },
              {
                'model': 'qwen-audio-3.1-understanding',
                'capabilities': ['TG'],
              },
              {
                'model': 'qwen-audio-3.0-asr-flash',
                'capabilities': ['ASR'],
              },
            ];
      return _ok({
        'success': true,
        'output': {'page_no': pages, 'total': 21, 'models': models},
      });
    });
    final result = await ModelCatalog.fetch(
      'sample',
      'llm-test',
      client: client,
    );
    expect(pages, 2);
    expect(result.asr, [
      ModelCatalog.filetransAsr,
      ModelCatalog.understandingAsr,
      ModelCatalog.flashAsr,
    ]);
    expect(result.text, ['qwen-plus-latest']);
    expect(ModelCatalog.perMinute(result.text.single), 0);
    expect(ModelCatalog.price(result.text.single), contains('在线'));
  });

  test(
    'Understanding remains selectable across different capability tags',
    () async {
      for (final cap in ['TG', 'Multimodal-Omni', 'Audio-Understanding']) {
        final result = await ModelCatalog.fetch(
          'sample',
          '',
          client: MockClient(
            (r) async => _ok({
              'output': {
                'total': 1,
                'models': [
                  {
                    'model': ModelCatalog.understandingAsr,
                    'capabilities': [cap],
                    'inference_metadata': {
                      'request_modality': ['Text', 'Audio'],
                      'response_modality': ['Text'],
                    },
                    'prices': [
                      {
                        'range_name': 'Default',
                        'prices': [
                          {
                            'type': 'input_token',
                            'price': '6',
                            'price_unit': '每百万tokens',
                          },
                          {
                            'type': 'output_token',
                            'price': '2.7',
                            'price_unit': '每百万tokens',
                          },
                        ],
                      },
                    ],
                  },
                ],
              },
            }),
          ),
        );
        expect(result.asr, [ModelCatalog.understandingAsr]);
        expect(result.text, isEmpty);
        expect(ModelCatalog.price(result.asr.single), contains('在线'));
        expect(
          ModelCatalog.perMinute(result.asr.single),
          closeTo(.005697, 1e-8),
        );
      }
    },
  );

  test(
    'unsupported native catalog can fall back on the same public host',
    () async {
      final client = MockClient((r) async {
        expect(r.url.host, 'dashscope.aliyuncs.com');
        if (r.url.path == '/api/v1/models') return http.Response('', 404);
        expect(r.url.path, '/compatible-mode/v1/models');
        return _ok({
          'data': [
            {'id': 'qwen-flash'},
            {'id': 'qwen-audio-3.1-understanding'},
            {'id': 'qwen-audio-3.0-asr-flash'},
            {'id': 'qwen-image'},
          ],
        });
      });
      final catalog = await ModelCatalog.fetch('sample', '', client: client);
      expect(catalog.text, ['qwen-flash']);
      expect(catalog.asr, [ModelCatalog.understandingAsr]);
    },
  );

  test(
    'does not follow redirects, request on invalid input or expose raw errors',
    () async {
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        expect(r.followRedirects, isFalse);
        return http.Response('private-value', calls == 1 ? 302 : 401);
      });
      for (final id in ['llm-x.example.org', '', '']) {
        await expectLater(
          ModelCatalog.fetch('private-value', id, client: client),
          throwsA(
            isA<ProcessingFailure>().having(
              (e) => e.message,
              'redacted',
              isNot(contains('private-value')),
            ),
          ),
        );
      }
      expect(calls, 2);
    },
  );
}
