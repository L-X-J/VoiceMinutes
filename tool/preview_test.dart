// Run explicitly with: flutter test --no-pub tool/preview_test.dart
// These previews render the production widgets. They do not exercise the
// microphone, secure storage or a cloud service.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/audio_storage.dart';
import 'package:voiceminutes/detail.dart';
import 'package:voiceminutes/import_progress.dart';
import 'package:voiceminutes/main.dart' show LibraryPage, appTheme;
import 'package:voiceminutes/minute_editor.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/onboarding.dart';
import 'package:voiceminutes/recorder.dart';
import 'package:voiceminutes/revision.dart';
import 'package:voiceminutes/settings.dart';
import 'package:voiceminutes/store.dart';

// The review dialog gets synthetic silent PCM. Nothing is read or saved to disk.
class _SilentClip extends Store {
  @override
  Future<Uint8List> read(Meeting m, int start, int end) async =>
      Uint8List((end - start) * 32);

  @override
  Future<void> save() async {}
}

Meeting _example() {
  final m =
      Meeting(
          id: 'fictional',
          dir: 'fixture',
          title: '秋季新品发布筹备会',
          ms: 1542000,
          created: DateTime(2026, 9, 16, 14, 30),
        )
        ..status = 'ready'
        ..favorite = true
        ..tags = ['新品', '设计']
        ..marks = [336000, 1199000]
        ..names = {'S1': '林夏', 'S2': '周远', 'S3': '陈雨'};
  const rows = [
    ('S1', '今天我们把发布会的形式定下来，也确认一下各组的交付时间。'),
    ('S2', '上次收集的反馈里，大家都希望多看真实场景。不如把开场演示放在户外。'),
    ('S3', '我赞成。拍摄地选在滨江公园怎么样？下午四点左右的光线会更好。'),
    ('S1', '那就确定在滨江公园拍摄，保留室内场地作为雨天备选。'),
    ('S2', '我来整理拍摄分镜，周五前发给大家确认。'),
    ('S3', '场地预约我负责，明天中午之前给大家答复。'),
  ];
  const starts = [0, 12000, 26000, 38000, 51000, 63000];
  for (final (i, row) in rows.indexed) {
    m.segments.add(
      Segment(
        id: 't$i',
        start: starts[i],
        end: starts[i] + 11000,
        speaker: row.$1,
        raw: row.$2,
        text: row.$2,
      ),
    );
  }
  m.minutes = {
    'summary': '发布会将通过户外实拍展示新品。团队确定了拍摄地点与雨天备选方案，分镜和场地预约由两人分别跟进。',
    'decisions': [
      {
        'text': '开场演示在滨江公园拍摄，下雨时改用室内场地。',
        'evidenceSegmentIds': ['t3'],
      },
    ],
    'actions': [
      {
        'text': '整理拍摄分镜，发给团队确认。',
        'ownerId': 'S2',
        'dueText': '周五前',
        'evidenceSegmentIds': ['t4'],
      },
      {
        'text': '确认场地预约。',
        'ownerId': 'S3',
        'dueText': '明天中午前',
        'evidenceSegmentIds': ['t5'],
      },
    ],
    'speakerSummaries': [
      {
        'text': '确定拍摄场地和雨天备选方案。',
        'ownerId': 'S1',
        'evidenceSegmentIds': ['t3'],
      },
    ],
  };
  return m;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // Host widget tests normally replace text with Ahem rectangles. Supply
    // the bundled font under the family the Android text theme requests.
    for (final family in ['Roboto', 'Noto Sans SC']) {
      await (FontLoader(family)
            ..addFont(rootBundle.load('assets/fonts/NotoSansSC-Regular.ttf')))
          .load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    Directory('docs/screens').createSync(recursive: true);
  });

  testWidgets('VoiceMinutes documentation renders', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(780, 1688);
    addTearDown(tester.view.reset);
    store.meetings.clear();
    final m = _example();
    store.meetings.add(m);
    for (final (i, row) in const [
      ('体验设计评审', 2467000, 'local'),
      ('九月门店运营周会', 1906000, 'ready'),
      ('品牌故事访谈', 1311000, 'local'),
      ('内容选题讨论', 2179000, 'ready'),
    ].indexed) {
      store.meetings.add(
        Meeting(
          id: 'prev$i',
          dir: 'prev$i',
          title: row.$1,
          ms: row.$2,
          created: DateTime(2026, 9, 15 - i, 10 + i, 0),
        )..status = row.$3,
      );
    }
    store.key = 'preview-only';
    store.autoUpdateCheck = false;
    final capture = GlobalKey();
    final navigation = GlobalKey<NavigatorState>();
    final history = Random(91);
    var tick = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(audio, (
      call,
    ) async {
      if (call.method == 'status') {
        final recording = store.recording!;
        tick++;
        final envelope = sin(tick / 7).abs();
        return {
          'state': 'recording',
          'dir': recording.dir,
          'ms': 685000 + 140 * tick,
          'level': pow(
            envelope * (.08 + .92 * history.nextDouble()),
            2,
          ).toDouble(),
        };
      }
      return null;
    });
    Future<void> snap(String name) async {
      await tester.pump();
      expect(tester.takeException(), isNull);
      final render =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await render.toImage(pixelRatio: 2);
        expect(image.width, 780);
        expect(image.height, tester.view.physicalSize.height.toInt());
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        File('docs/screens/$name.png')
            .writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> back() async {
      navigation.currentState!.pop();
      await tester.pumpAndSettle();
    }

    // Let the entire form fit in a single tall portrait capture, including
    // the price assumptions, automatic processing warnings and footer.
    Future<void> fitPage(Finder anchor) async {
      final position = Scrollable.of(tester.element(anchor)).position;
      // A lazy ListView refines its height estimate as rows become visible.
      for (var pass = 0; pass < 4 && position.maxScrollExtent >= 1; pass++) {
        final size = tester.view.physicalSize;
        final extra = (position.maxScrollExtent * tester.view.devicePixelRatio)
            .ceil();
        tester.view.physicalSize = Size(size.width, size.height + extra);
        await tester.pumpAndSettle();
      }
      expect(position.maxScrollExtent, lessThan(1));
    }

    // Standalone AppBar text styles have no family set on Android, where
    // the OS normally supplies the fallback. Use Noto in the headless test.
    final base = appTheme(Brightness.light);
    final theme = base.copyWith(
      appBarTheme: base.appBarTheme.copyWith(
        titleTextStyle: base.appBarTheme.titleTextStyle?.copyWith(
          fontFamily: 'Noto Sans SC',
        ),
      ),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          navigatorKey: navigation,
          routes: {
            '/settings': (_) => const SettingsPage(),
            '/key': (_) => const KeyPage(),
          },
          home: const LibraryPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await Future.wait([
        precacheImage(
          const AssetImage('assets/branding/wave.png'),
          navigation.currentContext!,
        ),
        for (final width in [136, 144, 152])
          precacheImage(
            ResizeImage(
              const AssetImage('assets/branding/icon-rounded.png'),
              width: width,
            ),
            navigation.currentContext!,
          ),
        precacheImage(
          const ResizeImage(AssetImage('assets/branding/wave.png'), width: 600),
          navigation.currentContext!,
        ),
      ]).timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(find.text('本机录音加密'), findsOneWidget);
    await snap('home');
    navigation.currentState!.push(
      MaterialPageRoute<void>(
        builder: (context) =>
            OnboardingPage(onFinish: () => Navigator.pop(context)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsOneWidget);
    await snap('onboarding');
    await tap(find.text('跳过'));

    // Show an explicit one-off opt-out, without changing the default.
    final shared = chooseSharedAudio(
      tester.element(find.byType(LibraryPage)),
      encrypted: store.encryptAudio,
      autoProcess: false,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('本次导入加密'));
    await tester.pumpAndSettle();
    expect(find.text('不加密导入'), findsOneWidget);
    await snap('share');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await shared, isNull);
    expect(store.encryptAudio, isTrue);

    final clip = Meeting(
      id: 'quiet',
      dir: 'synthetic',
      title: '9月16日 14:00 会议',
      ms: 32000,
    )..pendingReview = true;
    final library = _SilentClip()..meetings.add(clip);
    addTearDown(library.dispose);
    final decision = reviewRecording(
      tester.element(find.byType(LibraryPage)),
      clip,
      library: library,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('未检测到明显人声'), findsOneWidget);
    await snap('review');
    await tap(find.text('保存到会议库'));
    expect(await decision, isTrue);

    // Simulate the native decoder's progress without touching a local file.
    store.busy = true;
    store.importing = const ImportProgress(
      stage: '解码并加密保存',
      processedMs: 1323000,
      totalMs: 2100000,
      elapsedMs: 18000,
      background: true,
    );
    tester.element(find.byType(LibraryPage)).markNeedsBuild();
    await tester.pumpAndSettle();
    expect(find.text('63%'), findsOneWidget);
    expect(find.text('本机加密保存'), findsOneWidget);
    await snap('import');
    store.importing = null;
    store.busy = false;
    tester.element(find.byType(LibraryPage)).markNeedsBuild();
    await tester.pumpAndSettle();
    await tester.tap(find.text(m.title));
    await tester.pumpAndSettle();
    // The ASR response is available while the text model is still busy.
    final completed = m.minutes;
    final labels = m.names;
    m
      ..status = 'processing'
      ..progress = .78
      ..stage = '提取决议和待办'
      ..minutes = {}
      ..names = {'S1': '林夏'};
    store.backgroundProcessing = true;
    tester.element(find.byType(DetailPage)).markNeedsBuild();
    await tester.pumpAndSettle();
    await snap('speaker-progress');
    await tap(find.text('核对发言人'));
    await snap('speaker-review');
    await tap(find.text('纪要'));
    store.backgroundProcessing = false;
    m
      ..status = 'ready'
      ..progress = 0
      ..stage = ''
      ..minutes = completed
      ..names = labels;
    tester.element(find.byType(DetailPage)).markNeedsBuild();
    await tester.pumpAndSettle();
    await fitPage(find.text('会议摘要'));
    await snap('minutes');
    tester.view.physicalSize = const Size(780, 1688);
    await tester.pumpAndSettle();
    final detail = tester.element(find.byTooltip('导出与分享'));
    showMinuteEditor(detail, m, 'actions', entry: m.minutes['actions'].first);
    await tester.pumpAndSettle();
    expect(find.text('编辑待办事项'), findsOneWidget);
    await snap('edit');
    await back();

    // The response is a fixed fixture. It is previewed, never applied.
    navigation.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => RevisionPage(
          meeting: m,
          respond: (_) async => jsonEncode({
            'answer': '已在草稿中补上拍摄地点和雨天方案，两个待办的负责人和期限保持不变。',
            'changes': [
              {
                'op': 'edit',
                'section': 'summary',
                'index': 0,
                'text': '新品发布会的开场演示定在滨江公园拍摄，雨天改到室内。团队将分别跟进分镜和场地预约。',
                'ownerId': '',
                'dueText': '',
              },
            ],
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '请在摘要里写清具体拍摄地点，保留雨天备选方案。');
    await tap(find.byTooltip('发送'));
    await tap(find.text('同意并发送'));
    expect(find.byTooltip('撤销上轮'), findsOneWidget);
    await snap('revision');
    await back();

    await tap(find.byTooltip('导出与分享'));
    await tap(find.text('全部取消'));
    for (final option in [
      '会议摘要',
      '会议决议',
      '待办事项',
      '会议名称',
      '时间与时长',
      '发言人姓名',
      '原音时间点',
    ]) {
      await tap(find.text(option));
    }
    await snap('export-options');
    await tap(find.text('预览文件'));
    expect(find.text('${m.title}.pdf'), findsOneWidget);
    expect(find.text('逐字稿'), findsNothing);
    await snap('export-preview');
    await back();
    await back();

    await tester.tap(find.text('逐字稿'));
    await tester.pumpAndSettle();
    await fitPage(find.byTooltip('编辑发言').first);
    await snap('transcript');
    tester.view.physicalSize = const Size(780, 1688);
    await tester.pumpAndSettle();
    await tester.tap(find.text('发言人'));
    await tester.pumpAndSettle();
    await fitPage(find.byTooltip('设置姓名').first);
    await snap('speakers');
    tester.view.physicalSize = const Size(780, 1688);
    await tester.pumpAndSettle();
    navigation.currentState!.pop();
    await tester.pumpAndSettle();
    store.autoUpdateCheck = true;
    await tap(find.byTooltip('设置'));
    final version = File('pubspec.yaml')
        .readAsLinesSync()
        .firstWhere((line) => line.startsWith('version:'))
        .split(':')
        .last
        .trim();
    expect(find.text('VoiceMinutes   ·   v$version'), findsOneWidget);
    await fitPage(find.text('模型与费用'));
    await snap('settings');
    tester.view.physicalSize = const Size(780, 1688);
    await tester.pumpAndSettle();
    await tap(find.text('纪要设置'));
    await snap('minute-settings');
    await navigation.currentState!.maybePop();
    await tester.pumpAndSettle();
    // The model picker uses the bundled catalog without an account.
    store.key = '';
    await tester.tap(find.text('模型与费用'));
    await tester.pumpAndSettle();
    expect(find.text('推荐 · 原生区分发言人'), findsOneWidget);
    expect(find.textContaining('文件转写 · 整段最长 2 小时'), findsOneWidget);
    expect(find.textContaining('录音整段提交一次，不会切分'), findsOneWidget);
    await fitPage(find.text('语音转写（ASR）'));
    expect(find.text('纪要服务与思考强度').hitTestable(), findsOneWidget);
    await snap('models');
    await tap(find.text('纪要服务与思考强度'));
    tester.view.physicalSize = const Size(780, 1688);
    await tester.pumpAndSettle();
    await tap(find.text('DeepSeek 官方'));
    await fitPage(find.text('文字服务'));
    await snap('text-service');
    await tap(find.text('自定义 OpenAI 兼容接口'));
    await fitPage(find.text('文字服务'));
    await snap('custom-service');
    await navigation.currentState!.maybePop();
    await tester.pumpAndSettle();
    await tap(find.text('放弃修改'));
    await navigation.currentState!.maybePop();
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(780, 1688);
    await tester.pumpAndSettle();
    navigation.currentState!.pushNamed('/key');
    await tester.pumpAndSettle();
    await fitPage(find.text('连接你的百炼账号'));
    await snap('key');
    tester.view.physicalSize = const Size(780, 1688);
    await tester.pumpAndSettle();
    final rec =
        Meeting(
            id: 'record',
            dir: 'record',
            title: '9月16日 16:00 会议',
            ms: 685000,
          )
          ..status = 'recording'
          ..marks = [97000, 262000, 502000];
    store.meetings.insert(0, rec);
    store.recording = rec;
    store.micState = 'recording';
    navigation.currentState!.push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => const RecorderPage(),
      ),
    );
    for (var i = 0; i < 70; i++) {
      await tester.pump(const Duration(milliseconds: 140));
    }
    expect(find.text('本机加密保存'), findsOneWidget);
    await snap('recorder');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
