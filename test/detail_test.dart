import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/detail.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  bool fail = false;
  Map<String, String> data = {};

  @override
  Future<void> replace(Map<String, String> records) async {
    if (fail) throw StateError('out of space');
    data = records;
  }
}

void main() {
  late Meeting m;
  late _Memory vault;
  late List<MethodCall> calls;

  setUp(() {
    store.db = vault = _Memory();
    m = Meeting(id: 'example', title: '项目会议讨论', dir: 'recordings', ms: 7265000);
    store.meetings
      ..clear()
      ..add(m);
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audio, (call) async {
          calls.add(call);
          if (call.method == 'position') return {'playing': false, 'ms': 12100};
          return null;
        });
  });

  void ready() {
    m
      ..status = 'ready'
      ..segments = List.generate(
        100,
        (i) => Segment(
          id: 't${i * 12000}',
          start: i * 12000,
          end: i * 12000 + 10000,
          speaker: 'S${i % 2 + 1}',
          raw: '源文 $i',
          text: '校订 $i',
        ),
      )
      ..names = {'S1': '小张', 'S2': '小王'}
      ..markdown = '# 测试摘要\n\n小王负责复核';
  }

  Widget app() => MaterialApp(home: DetailPage(m));

  testWidgets('local audio can be played and marked without a cloud key', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    expect(find.text('转写并生成纪要'), findsOneWidget);
    await tester.tap(find.byTooltip('播放'));
    await tester.pumpAndSettle();
    expect(calls.first.method, 'play');
    await tester.tap(find.byIcon(Icons.bookmark_add_outlined));
    await tester.pump();
    expect(m.marks, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('transcript playback, search and raw comparison work', (
    tester,
  ) async {
    ready();
    await tester.pumpWidget(app());
    await tester.tap(find.text('逐字稿'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('00:12'));
    await tester.pumpAndSettle();
    expect(calls.first.arguments['ms'], 12000);
    await tester.enterText(find.byType(TextField), '订 99');
    await tester.pumpAndSettle();
    expect(find.text('校订 99'), findsOneWidget);
    await tester.tap(find.byTooltip('定位当前发言'));
    await tester.pumpAndSettle();
    expect(find.text('校订 1'), findsOneWidget);
    await tester.tap(find.text('查看原始转写'));
    await tester.pumpAndSettle();
    expect(find.text('源文 0'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'export uses the saved document while a new text task keeps running',
    (tester) async {
      ready();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      m
        ..status = 'processing'
        ..stage = '生成 Markdown 纪要'
        ..progress = .72
        ..checkpoint['asrDone'] = true;
      await tester.pumpWidget(app());
      await tester.tap(find.byTooltip('导出与分享'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('文档预览'), findsOneWidget);
      expect(m.status, 'processing');
      expect(m.checkpoint['asrDone'], true);
      expect(
        calls.where((c) => c.method == 'pause' || c.method == 'processingEnd'),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('speaker names are available as soon as ASR publishes turns', (
    tester,
  ) async {
    ready();
    m
      ..status = 'processing'
      ..stage = '生成 Markdown 纪要'
      ..progress = .72
      ..markdown = ''
      ..checkpoint['asrDone'] = true;
    await tester.pumpWidget(app());
    await tester.tap(find.text('核对发言人'));
    await tester.pumpAndSettle();
    expect(find.text('合并发言人'), findsWidgets);
    await tester.tap(find.byTooltip('设置姓名').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '张工');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂停并保存'));
    await tester.pumpAndSettle();
    expect(m.display('S1'), '张工');
    expect(m.status, 'processing');
    expect(jsonDecode(vault.data[m.id]!)['names']['S1'], '张工');

    await tester.tap(find.text('逐字稿'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('编辑发言').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置这位发言人的姓名'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '张老师');
    m
      ..status = 'ready'
      ..markdown = '# 讨论方案';
    await store.save();
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(m.display('S1'), '张老师');
    await tester.tap(find.text('纪要'));
    await tester.pumpAndSettle();
    expect(m.display('S1'), '张老师');
    expect(find.textContaining('逐字稿或发言人已修改'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('partial legacy speech stays locked until the last window', (
    tester,
  ) async {
    ready();
    m
      ..status = 'processing'
      ..markdown = ''
      ..checkpoint['cursor'] = 12000;
    await tester.pumpWidget(app());
    expect(find.text('核对发言人'), findsNothing);
    await tester.tap(find.text('发言人'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('设置姓名'), findsNothing);
    m
      ..status = 'failed'
      ..checkpoint.clear();
    await store.save();
    await tester.pumpAndSettle();
    expect(find.byTooltip('设置姓名'), findsWidgets);
    await tester.tap(find.text('纪要'));
    await tester.pumpAndSettle();
    expect(find.text('继续生成纪要'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cancelling a change leaves the current summary running', (
    tester,
  ) async {
    ready();
    m
      ..status = 'processing'
      ..markdown = '';
    m.segments = [m.segments.first, m.segments[1]..speaker = 'unknown'];
    await tester.pumpWidget(app());
    await tester.tap(find.text('发言人'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 段发言待确认'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '新的校订');
    await tester.tap(find.widgetWithText(ChoiceChip, '小张'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认并完成'));
    await tester.pumpAndSettle();
    expect(find.text('暂停并保存'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(m.status, 'processing');
    expect(m.segments.last.text, '校订 1');
    expect(m.segments.last.speaker, 'unknown');
    expect(find.text('新的校订'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'editing only pauses the active meeting and persists text-only resume',
    (tester) async {
      const channel =
          'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
      tester.binding.defaultBinaryMessenger.setMockMessageHandler(
        channel,
        (_) async => const StandardMessageCodec().encodeMessage([null]),
      );
      ready();
      m
        ..status = 'failed'
        ..markdown = ''
        ..checkpoint['asrDone'] = true;
      final local = Store()
        ..db = vault
        ..auto = true
        ..key = 'sk-offline'
        ..meetings.add(m);
      addTearDown(local.dispose);
      final another = Meeting.fromJson({...m.toJson(), 'id': 'other'}, '/');
      var reachedText = false;
      local.addListener(() {
        if (m.status != 'processing') return;
        if (m.stage == '准备处理会议') {
          local.pauseForTranscriptEdit(another);
        } else if (m.stage.startsWith('生成 Markdown 纪要')) {
          reachedText = true;
          local.pauseForTranscriptEdit(m);
          m.segments.first.speaker = 'S2';
        }
      });
      await tester.pumpWidget(app());
      await local.process(
        tester.element(find.byType(DetailPage)),
        m,
        automatic: true,
      );
      expect(reachedText, isTrue);
      expect(local.running, isFalse);
      final saved = Meeting.fromJson(jsonDecode(vault.data[m.id]!), '/');
      expect(saved.status, 'transcribed');
      expect(saved.error, isEmpty);
      expect(saved.segments.first.speaker, 'S2');
      expect(saved.transcriptionComplete, isTrue);
      await tester.pumpWidget(
        MaterialApp(home: DetailPage(saved, key: const Key('restored'))),
      );
      await tester.pumpAndSettle();
      expect(find.text('继续生成纪要'), findsOneWidget);
      expect(find.text('转写并生成纪要'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('narrow speaker view supports resetting a speaker name', (
    tester,
  ) async {
    ready();
    tester.view.physicalSize = const Size(320, 620);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.tap(find.text('发言人'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置姓名').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(m.display('S1'), '说话人 1');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'unassigned speech remains editable outside the participant count',
    (tester) async {
      ready();
      m.segments = [m.segments.first, m.segments[1]..speaker = 'unknown'];
      await tester.pumpWidget(app());
      await tester.tap(find.text('发言人'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('设置姓名'), findsOneWidget);
      expect(find.text('合并发言人'), findsNothing);
      await tester.tap(find.text('1 段发言待确认'));
      await tester.pumpAndSettle();
      expect(find.text('确认发言人'), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.enterText(find.byType(TextFormField), '更新后的发言');
      await tester.pump();
      await tester.tap(find.text('仅保存文字'));
      await tester.pumpAndSettle();
      expect(m.segments.last.text, '更新后的发言');
      expect(m.segments.last.speaker, 'unknown');
      expect(m.names.containsKey('unknown'), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('dark transcript view fits large labels and wide screens', (
    tester,
  ) async {
    ready();
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: DetailPage(m),
        ),
      ),
    );
    await tester.tap(find.text('逐字稿'));
    await tester.pumpAndSettle();
    expect(find.text('校订 0'), findsOneWidget);
    tester.view.physicalSize = const Size(840, 390);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('review plays a bounded clip and advances only after saving', (
    tester,
  ) async {
    ready();
    m.markdown = '会议摘要';
    m.segments = m.segments.take(5).toList();
    final first = m.segments[1]
      ..speaker = 'unknown'
      ..start = 12020
      ..end = 12100;
    m.segments[3].speaker = m.segments[4].speaker = 'unknown';
    await tester.pumpWidget(app());
    await tap(tester, find.text('发言人'));
    await tap(tester, find.text('3 段发言待确认'));
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('00:12.020 – 00:12.100'), findsOneWidget);
    await tester.tap(find.text('播放原音'));
    await tester.pump();
    expect(calls.last.method, 'play');
    expect(calls.last.arguments['ms'], first.start);
    expect(calls.last.arguments['endMs'], first.end);
    await tester.pump(const Duration(milliseconds: 230));
    expect(find.text('重播原音'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), '第一段校订');
    await tap(tester, find.text('新建说话人 3'));
    vault.fail = true;
    await tap(tester, find.text('确认并下一段'));
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(first.speaker, 'unknown');
    expect(first.text, '校订 1');
    expect(m.markdownStale, isFalse);

    vault.fail = false;
    await tester.tap(find.text('重播原音'));
    await tester.pump();
    await tap(tester, find.text('确认并下一段'));
    expect(calls.last.method, 'pausePlayer');
    expect(jsonDecode(vault.data[m.id]!)['segments'][1]['speaker'], 'S3');
    expect(first.text, '第一段校订');
    expect(first.raw, '源文 1');
    expect(m.markdownStale, isTrue);
    expect(find.text('2 / 3'), findsOneWidget);
    expect(find.text('校订 3'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '说话人 3'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is ChoiceChip && w.selected),
      findsNothing,
    );
    await tap(tester, find.text('跳过'));
    expect(find.text('3 / 3'), findsOneWidget);
    await tap(tester, find.text('多人重叠'));
    await tap(tester, find.text('确认并完成'));
    expect(find.text('确认发言人'), findsNothing);
    expect(m.segments[3].speaker, 'unknown');
    expect(m.segments.last.overlap, isTrue);
    expect(find.text('1 段发言待确认'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('regeneration warns before replacing Markdown edits', (
    tester,
  ) async {
    ready();
    final oldKey = store.key;
    store.key = 'fixture';
    addTearDown(() => store.key = oldKey);
    final original = m.markdown;
    await tester.pumpWidget(app());
    await tap(tester, find.byTooltip('更多操作'));
    await tap(tester, find.text('重新生成纪要'));
    expect(find.textContaining('替换现有纪要'), findsOneWidget);
    await tap(tester, find.text('取消'));
    expect(m.markdown, original);
    expect(m.status, 'ready');
    expect(calls.where((c) => c.method == 'processingStart'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
