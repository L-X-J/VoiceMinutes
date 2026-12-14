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
      ..minutes = {
        'summary': '测试摘要',
        'actions': [
          {
            'ownerId': 'S2',
            'text': '小王负责复核',
            'dueText': '周五',
            'evidenceSegmentIds': ['t12000'],
          },
        ],
      };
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

  testWidgets(
    'minutes point to audio, transcript search and raw comparison work',
    (tester) async {
      ready();
      await tester.pumpWidget(app());
      await tester.tap(find.text('00:12'));
      await tester.pumpAndSettle();
      expect(calls.first.arguments['ms'], 12000);
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(m.minutes['actions'][0]['done'], true);
      await tester.tap(find.text('逐字稿'));
      await tester.pumpAndSettle();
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
    },
  );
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
        ..stage = '校对逐字稿'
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
      ..stage = '校对逐字稿'
      ..progress = .72
      ..minutes.clear()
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
      ..minutes = {
        'summary': '讨论方案',
        'speakerSummaries': [
          {'ownerId': 'S1', 'text': '核对进度'},
        ],
      };
    await store.save();
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(m.display('S1'), '张老师');
    await tester.tap(find.text('纪要'));
    await tester.pumpAndSettle();
    expect(find.textContaining('张老师'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('partial legacy speech stays locked until the last window', (
    tester,
  ) async {
    ready();
    m
      ..status = 'processing'
      ..minutes.clear()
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
      ..minutes.clear();
    m.segments = [m.segments.first, m.segments[1]..speaker = 'unknown'];
    await tester.pumpWidget(app());
    await tester.tap(find.text('发言人'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 段发言待确认'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '新的校订');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('暂停并保存'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(m.status, 'processing');
    expect(m.segments.last.text, '校订 1');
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
        ..minutes.clear()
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
        } else if (m.stage.startsWith('校对逐字稿')) {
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
      expect(find.text('1 个发言人标签'), findsOneWidget);
      await tester.tap(find.text('发言人'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('设置姓名'), findsOneWidget);
      expect(find.text('合并发言人'), findsNothing);
      await tester.tap(find.text('1 段发言待确认'));
      await tester.pumpAndSettle();
      expect(find.text('修改发言'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '更新后的发言');
      await tester.tap(find.text('保存'));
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

  testWidgets(
    'local action can be assigned and exported without a transcript',
    (tester) async {
      await tester.pumpWidget(app());
      await tap(tester, find.text('添加条目'));
      await tap(tester, find.text('待办事项'));
      await tester.enterText(find.byType(TextFormField).first, '   ');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '保存'))
            .onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextFormField).first, '  复核预算  ');
      await tester.enterText(find.byKey(const ValueKey('ownerName')), '林夏');
      await tester.enterText(find.byKey(const ValueKey('dueText')), '下周一');
      expect(m.minutes, isEmpty);
      await tester.pumpAndSettle();
      await tap(tester, find.text('保存'));
      final saved = jsonDecode(vault.data[m.id]!)['minutes']['actions'].single;
      expect(saved, {
        'text': '复核预算',
        'ownerId': null,
        'ownerName': '林夏',
        'dueText': '下周一',
        'done': false,
        'evidenceSegmentIds': [],
      });
      expect(m.status, 'local');
      await tester.ensureVisible(find.text('林夏  ·  下周一'));
      expect(find.text('无原文引用'), findsOneWidget);
      await tap(tester, find.byType(Checkbox));
      expect(m.minutes['actions'].single['done'], isTrue);
      await tap(tester, find.byTooltip('导出与分享'));
      expect(find.text('预览文件'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('editing keeps the original until save and supports retry', (
    tester,
  ) async {
    ready();
    m.minutes['actions'].single['done'] = true;
    final original = jsonEncode(m.minutes);
    await tester.pumpWidget(app());
    await tap(tester, find.byTooltip('编辑条目'));
    await tester.enterText(find.byType(TextFormField).first, '不保存的草稿');
    await tap(tester, find.text('取消'));
    expect(jsonEncode(m.minutes), original);
    expect(vault.data, isEmpty);
    await tap(tester, find.byTooltip('编辑条目'));
    await tester.enterText(find.byType(TextFormField).first, '按原计划复核');
    await tester.enterText(find.byKey(const ValueKey('dueText')), '周四');
    await tap(tester, find.byType(DropdownButtonFormField<String>));
    await tap(tester, find.text('手动填写姓名').last);
    await tester.enterText(find.byKey(const ValueKey('ownerName')), '张琪');
    vault.fail = true;
    await tap(tester, find.text('保存'));
    expect(jsonEncode(m.minutes), original);
    expect(find.textContaining('未能保存'), findsOneWidget);
    vault.fail = false;
    await tap(tester, find.text('保存'));
    final row = m.minutes['actions'].single;
    expect(row['text'], '按原计划复核');
    expect(row['ownerName'], '张琪');
    expect(row['ownerId'], isNull);
    expect(row['dueText'], '周四');
    expect(row['done'], isTrue);
    expect(row['evidenceSegmentIds'], ['t12000']);
    expect(m.names, {'S1': '小张', 'S2': '小王'});
    await tap(tester, find.byTooltip('编辑条目'));
    await tap(tester, find.byType(DropdownButtonFormField<String>));
    await tap(tester, find.text('小张').last);
    await tap(tester, find.text('保存'));
    expect(m.minutes['actions'].single['ownerId'], 'S1');
    expect(m.minutes['actions'].single.containsKey('ownerName'), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('source selection uses stable IDs and is reversible', (
    tester,
  ) async {
    ready();
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tap(tester, find.byTooltip('编辑条目'));
    await tap(tester, find.text('引用逐字稿'));
    await tester.enterText(find.byType(TextField), '校订 99');
    await tester.pumpAndSettle();
    await tap(tester, find.byType(CheckboxListTile));
    await tap(tester, find.text('确定'));
    expect(find.byType(InputChip), findsNWidgets(2));
    expect(m.minutes['actions'].single['evidenceSegmentIds'], ['t12000']);
    await tap(tester, find.text('取消'));
    expect(m.minutes['actions'].single['evidenceSegmentIds'], ['t12000']);
    await tap(tester, find.byTooltip('编辑条目'));
    await tap(tester, find.text('引用逐字稿'));
    await tap(tester, find.text('校订 1'));
    await tap(tester, find.text('校订 2'));
    await tap(tester, find.text('确定'));
    await tap(tester, find.text('保存'));
    expect(m.minutes['actions'].single['evidenceSegmentIds'], ['t24000']);
    await tap(tester, find.text('00:24'));
    expect(calls.first.arguments['ms'], 24000);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'deletion requires confirmation and the last item clears minutes',
    (tester) async {
      ready();
      final original = jsonEncode(m.minutes);
      await tester.pumpWidget(app());
      await tap(tester, find.byTooltip('编辑条目'));
      await tap(tester, find.text('删除条目'));
      await tap(tester, find.text('取消').last);
      expect(jsonEncode(m.minutes), original);
      await tap(tester, find.text('删除条目'));
      await tap(tester, find.text('确认删除'));
      expect(m.minutes['actions'], isEmpty);
      expect(m.minutes['summary'], '测试摘要');
      await tap(tester, find.byTooltip('编辑摘要'));
      await tap(tester, find.text('删除摘要'));
      await tap(tester, find.text('确认删除'));
      expect(m.minutes, isEmpty);
      expect(m.segments, hasLength(100));
      await tap(tester, find.text('添加条目'));
      await tap(tester, find.text('会议摘要').last);
      await tester.enterText(find.byType(TextFormField), '手动补充的摘要');
      await tester.pumpAndSettle();
      await tap(tester, find.text('保存'));
      expect(m.minutes, {'summary': '手动补充的摘要'});
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('all sections are available without a model or cloud request', (
    tester,
  ) async {
    ready();
    await tester.pumpWidget(app());
    await tap(tester, find.text('对话修订'));
    expect(find.text('先配置纪要服务'), findsOneWidget);
    await tap(tester, find.text('取消'));
    for (final (label, section) in const [
      ('已确认决议', 'decisions'),
      ('待确认', 'uncertainties'),
      ('讨论与提议', 'proposals'),
      ('个人发言', 'speakerSummaries'),
    ]) {
      await tap(tester, find.text('添加条目'));
      await tap(tester, find.text(label).last);
      await tester.enterText(find.byType(TextFormField).first, '记录$label');
      await tester.pumpAndSettle();
      if (section == 'speakerSummaries') {
        await tap(tester, find.byType(DropdownButtonFormField<String>));
        await tap(tester, find.text('小王').last);
      }
      await tap(tester, find.text('保存'));
      expect(m.minutes[section].single['text'], '记录$label');
      expect(m.minutes[section].single['evidenceSegmentIds'], isEmpty);
    }
    expect(m.minutes['speakerSummaries'].single['ownerId'], 'S2');
    expect(m.minutes['actions'].single['evidenceSegmentIds'], ['t12000']);
    expect(m.minutes['summary'], '测试摘要');
    expect(calls.where((c) => c.method == 'processingStart'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'regeneration warns before replacing edits or completion status',
    (tester) async {
      ready();
      final oldKey = store.key;
      store.key = 'fixture';
      addTearDown(() => store.key = oldKey);
      final original = jsonEncode(m.minutes);
      await tester.pumpWidget(app());
      await tap(tester, find.byTooltip('更多操作'));
      await tap(tester, find.text('重新生成纪要'));
      expect(find.textContaining('覆盖现有纪要'), findsOneWidget);
      await tap(tester, find.text('取消'));
      expect(jsonEncode(m.minutes), original);
      expect(m.status, 'ready');
      expect(calls.where((c) => c.method == 'processingStart'), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
