import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/detail.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  @override
  Future<void> replace(Map<String, String> records) async {}
}

void main() {
  late Meeting m;
  late List<MethodCall> calls;

  setUp(() {
    store.db = _Memory();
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
}
