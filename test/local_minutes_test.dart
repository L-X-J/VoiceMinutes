import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/local_minutes.dart';
import 'package:voiceminutes/ai/text_endpoint.dart';
import 'package:voiceminutes/detail.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/platforms/apple_minutes.dart';
import 'package:voiceminutes/settings.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  bool fail = false;
  Map<String, String> records = {};

  @override
  Future<void> replace(Map<String, String> records) async {
    if (fail) throw StateError('disk full');
    this.records = records;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vm/apple_minutes');
  const document = '  **暂缓上线**，等法务确认。\n\n- 小陈周四前发测试报告。  \n- 客户反馈待分配。\n';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Meeting m;
  late _Memory vault;
  late LocalMinutesJob job;
  late List<String> stages;
  late List<MethodCall> calls;
  late int units;
  late FutureOr<String> Function(String rules, String input) respond;

  Future<LocalMinutesDraft> generate() =>
      store.generateLocalMinutes(m, job, stages.add);

  setUp(() {
    units = 1200;
    stages = [];
    calls = [];
    job = LocalMinutesJob(AppleMinutesModel('operation'));
    m = Meeting(id: 'meeting', title: '项目例会', dir: 'example', ms: 8000)
      ..status = 'transcribed'
      ..progress = .71
      ..checkpoint = {'asrDone': true, 'asrModel': Meeting.offlineAsrModel}
      ..names = {'S1': '小林'}
      ..segments = [
        Segment(
          id: 't0',
          start: 0,
          end: 2200,
          speaker: 'S1',
          text: '争取周五上线。',
          raw: '未校订',
        ),
        Segment(
          id: 't1',
          start: 2300,
          end: 6000,
          speaker: 'S2',
          raw: '先不上线，等法务确认。小陈周四前发测试报告。',
        ),
        Segment(
          id: 't2',
          start: 6000,
          end: 8000,
          speaker: 'S3',
          text: '好。客户反馈谁负责下次定。',
        ),
      ];
    store.db = vault = _Memory();
    store.meetings
      ..clear()
      ..add(m);
    store.markdownPrompt = defaultMarkdownPrompt;
    respond = (_, _) => document;
    messenger.setMockMethodCallHandler(audio, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'availability') return 'available';
      calls.add(call);
      return switch (call.method) {
        'prepare' => {'units': units, 'tokens': 2048},
        'respond' => await respond(
          call.arguments['instructions'],
          call.arguments['text'],
        ),
        'cancel' => null,
        _ => fail('unexpected method'),
      };
    });
  });

  test('empty and unfinished transcripts never reach the model', () async {
    m.checkpoint = {'cursor': 100};
    await expectLater(generate(), throwsA(isA<ProcessingFailure>()));
    m.checkpoint = {'asrDone': true};
    m.segments = [
      Segment(id: 'blank', start: 0, end: 1, speaker: 'S1', text: ' \n '),
    ];
    await expectLater(
      generate(),
      throwsA(predicate((e) => '$e' == '暂无可总结的内容')),
    );
    expect(calls, isEmpty);
    expect(store.running, isFalse);
  });

  test(
    'short input uses corrections, timestamps, labels and preferences once',
    () async {
      store.markdownPrompt = '按时间线写。';
      final before = jsonEncode(m);
      final draft = await generate();
      expect(calls.map((c) => c.method), ['prepare', 'respond']);
      final args = calls.last.arguments;
      expect(
        args['instructions'],
        allOf(contains('按时间线写。'), contains('明确分派'), isNot(contains('小林'))),
      );
      expect(
        args['text'],
        allOf(
          contains('["t0",0,2200,"S1","小林"]'),
          contains('争取周五'),
          contains('等法务确认'),
          isNot(contains('未校订')),
        ),
      );
      expect(draft.markdown, document);
      expect(jsonEncode(m), before);
      expect(vault.records, isEmpty);
      await store.replaceMarkdown(m, draft.markdown, generated: draft);
      expect(jsonDecode(vault.records[m.id]!)['markdown'], document);
      expect(m.status, 'ready');
      expect(m.transcribedLocally, isTrue);
      expect(m.usage, isEmpty);
    },
  );

  test('serial reductions carry repeated proposals, withdrawal and the last unassigned task', () async {
    units = 145;
    final first = '争取周五上线。';
    const last = '暂缓上线，等法务确认。客户反馈待分配。';
    final original = first + '其他讨论🗓。' * 115 + first + '其他意见。' * 89 + last;
    m.segments = [m.segments.first..text = original];
    final accepted = StringBuffer();
    var rejected = false;
    respond = (rules, input) {
      if (!rejected) {
        rejected = true;
        throw PlatformException(code: 'context');
      }
      if (rules.contains('工作笔记')) {
        if (!input.startsWith('分段笔记')) {
          final body =
              jsonDecode(input.substring(input.indexOf('] ') + 2)) as String;
          accepted.write(body);
        }
        return [
          if (input.contains(first)) first,
          if (input.contains(last)) last,
          '[t0] 其他讨论',
        ].join();
      }
      expect(input.indexOf(first), greaterThanOrEqualTo(0));
      expect(input.indexOf(last), greaterThan(input.indexOf(first)));
      expect(
        rules,
        allOf(contains('合并'), contains('撤销'), contains('只输出 Markdown 正文')),
      );
      return document;
    };
    final draft = await generate();
    expect(accepted.toString(), original);
    expect(stages, contains(startsWith('正在整理第 2/')));
    expect(stages, contains(startsWith('正在合并第')));
    expect(stages.last, '正在汇总纪要');
    expect(draft.markdown, document);
  });

  test(
    'model availability errors stay local and do not expose raw errors',
    () async {
      m.markdown = '旧稿';
      final before = jsonEncode(m);
      final messages = <String>{};
      for (final code in ['os', 'device', 'disabled', 'notReady', 'language']) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'prepare');
          throw PlatformException(code: code, message: 'private input');
        });
        await expectLater(
          generate(),
          throwsA(
            isA<ProcessingFailure>().having(
              (e) {
                messages.add(e.message);
                return e.message;
              },
              'safe message',
              isNot(contains('private input')),
            ),
          ),
        );
      }
      expect(messages, hasLength(5));
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(
          code: 'private input',
          message: m.title,
          details: document,
        );
      });
      await expectLater(generate(), throwsA(isA<ProcessingFailure>()));
      final report = await AppleMinutesModel.diagnostics();
      expect(report, contains('prepare=deviceNotEligible'));
      expect(report, contains('prepare=failed'));
      expect(report, contains('diagnostics=platformError'));
      for (final value in ['private input', m.title, document, '争取周五', '小林']) {
        expect(report, isNot(contains(value)));
      }
      expect(jsonEncode(m), before);
      expect(vault.records, isEmpty);
    },
  );

  test('incomplete, empty or repeatedly oversized replies never replace the original', () async {
    m.markdown = '旧稿';
    m.segments.first.text = '正文' * 500;
    final before = jsonEncode(m);
    units = 450;
    var request = 0;
    respond = (_, _) => ++request == 1 ? '第一段' : '  ';
    await expectLater(generate(), throwsA(isA<ProcessingFailure>()));
    expect(request, 2);
    units = 2000;
    request = 0;
    respond = (_, _) {
      request++;
      throw PlatformException(code: 'context');
    };
    await expectLater(generate(), throwsA(isA<ProcessingFailure>()));
    expect(request, inInclusiveRange(2, 4));
    expect(jsonEncode(m), before);
    expect(vault.records, isEmpty);
  });

  test(
    'changed source or original invalidates the result before preview and save',
    () async {
      m.markdown = '旧稿';
      respond = (_, _) {
        m.names['S1'] = '新姓名';
        return document;
      };
      await expectLater(generate(), throwsA(isA<ProcessingFailure>()));
      respond = (_, _) => document;
      final draft = await generate();
      Future<void> save() =>
          store.replaceMarkdown(m, document, generated: draft);
      m.segments.last.text = '更正';
      await expectLater(save(), throwsA(isA<ProcessingFailure>()));
      m.segments.last.text = '好。客户反馈谁负责下次定。';
      m.markdown = '他人编辑';
      await expectLater(save(), throwsA(isA<ProcessingFailure>()));
      expect(m.markdown, '他人编辑');
      expect(vault.records, isEmpty);
    },
  );

  test('storage failure rolls back the document, status, stale flag and paused cloud job', () async {
    m
      ..markdown = '旧稿'
      ..markdownStale = true
      ..checkpoint['markdownJob'] = {'memo': {}};
    final before = jsonEncode(m);
    final draft = await generate();
    vault.fail = true;
    await expectLater(
      store.replaceMarkdown(m, document, generated: draft),
      throwsStateError,
    );
    expect(jsonEncode(m), before);
    vault.fail = false;
    await store.replaceMarkdown(m, document, generated: draft);
    expect(m.markdownStale, isFalse);
    expect(m.markdownRevisions.single['markdown'], '旧稿');
    expect(m.transcribedLocally, isTrue);
    expect(m.checkpoint.containsKey('markdownJob'), isFalse);
  });

  testWidgets(
    'iOS shows local actions only after a positive check and refreshes them on resume',
    (tester) async {
      final first = Completer<String>();
      FutureOr<String> status = first.future;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'availability');
        expect(call.arguments, isNull);
        return await status;
      });
      final button = find.text('本机生成纪要 · 无需密钥');
      await tester.pumpWidget(MaterialApp(home: DetailPage(m)));
      expect(button, findsNothing);
      Future<void> resume(String next) async {
        status = next;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      }

      await resume('device');
      first.complete('available');
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      expect(find.textContaining('Apple 智能'), findsNothing);
      expect(find.text('云端生成纪要'), findsWidgets);
      await resume('available');
      expect(button, findsWidgets);
      status = 'notReady';
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('availabilityChanged')),
        null,
      );
      await tester.pumpAndSettle();
      expect(button, findsNothing);
      for (final code in ['os', 'disabled', 'language', 'unknown']) {
        await resume(code);
        expect(button, findsNothing);
      }
      expect(vault.records, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'failed iOS availability checks hide both local menus and preserve the current document',
    (tester) async {
      m
        ..status = 'ready'
        ..markdown = '既有纪要';
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'unavailable');
      });
      await tester.pumpWidget(MaterialApp(home: DetailPage(m)));
      await tester.pumpAndSettle();
      for (final menu in ['更多操作', 'Markdown 操作']) {
        await tester.tap(find.byTooltip(menu));
        await tester.pumpAndSettle();
        expect(find.text('本机生成纪要'), findsNothing);
        expect(find.textContaining('云端重新生成'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(m.markdown, '既有纪要');
      expect(vault.records, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS settings preview and copy safe diagnostics even when the model is hidden',
    (tester) async {
      final copied = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text']);
        }
        return null;
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments, isNull);
        if (call.method == 'availability') return 'device';
        expect(call.method, 'diagnostics');
        return {
          'status': 'device',
          'model': 'iPhone18,1',
          'iOS': '26.3',
          'writingToolsSupported': true,
          'language': 'zh-Hans-CN',
          'region': 'CN',
          'appVersion': '1.0.0',
          'build': '10',
          'unexpected': m.title,
        };
      });
      await tester.pumpWidget(
        const MaterialApp(home: SettingsPage(initialMinutes: true)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('deviceNotEligible'), findsOneWidget);
      expect(find.text('本机生成纪要 · 无需密钥'), findsNothing);
      final view = find.text('查看诊断日志');
      await tester.ensureVisible(view);
      await tester.tap(view);
      await tester.pumpAndSettle();
      expect(copied, isEmpty);
      final preview = tester
          .widget<SelectableText>(find.byType(SelectableText))
          .data!;
      expect(preview, contains('writingToolsSupported=true'));
      expect(
        preview,
        contains('SystemLanguageModel.default.availability=deviceNotEligible'),
      );
      expect(preview, contains('supportsLocale(zh-Hans)=notChecked'));
      expect(preview, contains('availability=deviceNotEligible'));
      expect(preview, contains('model=iPhone18,1 iOS=26.3'));
      expect(preview, isNot(contains(m.title)));
      expect(preview, isNot(contains(store.markdownPrompt)));
      await tester.tap(find.text('复制日志'));
      await tester.pumpAndSettle();
      expect(copied, [preview]);
      expect(find.text('日志已复制'), findsOneWidget);
      expect(vault.records, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS cancellation ignores a late reply without starting a cloud job',
    (tester) async {
      final pending = Completer<String>();
      respond = (_, _) => pending.future;
      await tester.pumpWidget(MaterialApp(home: DetailPage(m)));
      await tester.pumpAndSettle();
      final start = find.text('本机生成纪要 · 无需密钥').first;
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('正在本机生成纪要'), findsOneWidget);
      expect(store.running, isTrue);
      await tester.tap(find.text('取消生成'));
      await tester.pump();
      expect(calls.last.method, 'cancel');
      expect(calls.last.arguments['id'], calls.first.arguments['id']);
      pending.complete(document);
      await tester.pumpAndSettle();
      expect(store.running, isFalse);
      expect(find.text('本机纪要草稿'), findsNothing);
      expect(m.markdown, isEmpty);
      expect(vault.records, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS preview is editable and a replacement needs separate consent',
    (tester) async {
      m
        ..markdown = '旧稿'
        ..status = 'ready';
      await tester.pumpWidget(MaterialApp(home: DetailPage(m)));
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('Markdown 操作'));
      await tap(find.text('本机生成纪要'));
      expect(find.text('本机纪要草稿'), findsOneWidget);
      expect(m.markdown, '旧稿');
      await tap(find.byTooltip('编辑源码').last);
      await tester.enterText(find.byType(TextField).last, '# 校订后\n\n$document');
      await tap(find.text('保存'));
      await tap(find.text('取消'));
      expect(m.markdown, '旧稿');
      expect(vault.records, isEmpty);
      await tap(find.text('保存'));
      await tap(find.text('确认替换'));
      expect(m.markdown, '# 校订后\n\n$document');
      expect(m.markdownRevisions.single['markdown'], '旧稿');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
