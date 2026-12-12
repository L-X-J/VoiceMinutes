import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/audio_storage.dart';
import 'package:voiceminutes/import_progress.dart';
import 'package:voiceminutes/main.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/recorder.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  Map<String, String> records = {};
  @override
  Future<void> replace(Map<String, String> records) async {
    this.records = records;
  }
}

void main() {
  late _Memory db;

  setUp(() {
    db = _Memory();
  });

  tearDown(() {
    store.recording = null;
  });

  Future<void> narrow(
    WidgetTester tester,
    Widget body, {
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(theme: appTheme(Brightness.light), home: body),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('home requires confirmation to persist unencrypted audio', (
    tester,
  ) async {
    store.db = db;
    await narrow(tester, const LibraryPage());
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(find.text('适用于新录音和导入文件'), findsOneWidget);
    expect(find.text('立即录音'), findsOneWidget);
    expect(find.text('上传录音'), findsOneWidget);

    Future<void> toggle() async {
      await tester.tap(find.text('本机录音加密'));
      await tester.pumpAndSettle();
    }

    await toggle();
    expect(find.text('关闭本机录音加密？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.encryptAudio, isTrue);
    expect(db.records, isEmpty);

    await toggle();
    await tester.tap(find.text('确认关闭'));
    await tester.pumpAndSettle();
    expect(store.encryptAudio, isFalse);
    expect(jsonDecode(db.records['_settings']!)['encryptAudio'], isFalse);
    expect(find.text('新录音和导入文件将明文保存'), findsOneWidget);
    await toggle();
    expect(store.encryptAudio, isTrue);
    expect(jsonDecode(db.records['_settings']!)['encryptAudio'], isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('share distinguishes cancel from an explicit one-time override', (
    tester,
  ) async {
    store.db = db;
    await narrow(tester, const Scaffold());
    final context = tester.element(find.byType(Scaffold));
    final shared = chooseSharedAudio(
      context,
      encrypted: store.encryptAudio,
      autoProcess: true,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('按量计费'), findsOneWidget);
    await tester.tap(find.text('本次导入加密'));
    await tester.pumpAndSettle();
    expect(find.textContaining('只省去加密步骤'), findsOneWidget);
    expect(find.textContaining('应用私有目录'), findsOneWidget);
    await tester.tap(find.text('不加密导入'));
    await tester.pumpAndSettle();
    expect(await shared, isFalse);
    expect(store.encryptAudio, isTrue);

    final cancelled = chooseSharedAudio(
      context,
      encrypted: false,
      autoProcess: false,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('不会自动上传'), findsOneWidget);
    expect(find.text('不加密导入'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await cancelled, isNull);
    expect(db.records, isEmpty);
  });

  testWidgets(
    'narrow home and share controls remain reachable with large text',
    (tester) async {
      await narrow(tester, const LibraryPage(), scale: 1.65);
      expect(find.text('本机录音加密'), findsOneWidget);
      final shared = chooseSharedAudio(
        tester.element(find.byType(LibraryPage)),
        encrypted: false,
        autoProcess: false,
      );
      await tester.pumpAndSettle();
      expect(find.text('不加密导入'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(await shared, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('recording labels show current mode, independent of preference', (
    tester,
  ) async {
    store.recording = Meeting(
      id: 'rec',
      dir: 'local',
      title: '录音',
      audioEncrypted: false,
    )..status = 'recording';
    await narrow(tester, const LibraryPage());
    expect(find.text('本机未加密'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('返回录音'), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(home: RecorderPage()));
    expect(find.text('本机未加密'), findsOneWidget);
    expect(find.byIcon(Icons.lock_open_rounded), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('import mode survives polling and matches processing details', (
    tester,
  ) async {
    final info = const ImportProgress(
      shared: true,
      encrypted: false,
    ).update({'stage': '正在解码', 'processedMs': 2000, 'totalMs': 8000}, 1500);
    expect(info.encrypted, isFalse);
    expect(info.shared, isTrue);
    await narrow(tester, Scaffold(body: ImportPanel(info)));
    expect(find.text('本机未加密'), findsOneWidget);
    expect(find.byIcon(Icons.lock_open_rounded), findsOneWidget);
    expect(find.textContaining('仍需解码和转换格式'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
    expect(find.textContaining('音频已加密'), findsNothing);
    expect(
      const ImportProgress(encrypted: false, saving: true).detail,
      contains('音频未加密'),
    );
    expect(const ImportProgress(saving: true).detail, contains('音频已加密'));
  });
}
