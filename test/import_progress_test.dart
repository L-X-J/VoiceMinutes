import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/import_progress.dart';
import 'package:voiceminutes/main.dart';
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
  TestWidgetsFlutterBinding.ensureInitialized();
  final mock =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Store local;
  late _Memory db;
  setUp(() {
    db = _Memory();
    local = Store()
      ..db = db
      ..root = '/voice';
  });
  tearDown(() {
    mock.setMockMethodCallHandler(audio, null);
    local.dispose();
  });
  test('indeterminate import is described and reported progress never runs backwards', () {
    final start = const ImportProgress().update({
      'stage': '读取文件',
      'processedMs': 13000,
    }, 4000);
    expect(start.fraction, isNull);
    expect(start.detail, contains('00:13'));
    final known = start.update({
      'stage': '解码并加密保存',
      'processedMs': 20000,
      'totalMs': 80000,
    }, 7700);
    expect(known.fraction, .25);
    expect(
      known.update({'stage': '解码并加密保存', 'processedMs': 3200}, 10000).fraction,
      .25,
    );
    expect(
      known.update({'stage': '解码并加密保存', 'processedMs': 89000}, 30000).fraction,
      lessThan(1),
    );
  });

  testWidgets(
    'visible progress, cancellation and cleanup do not create a meeting',
    (tester) async {
      final done = Completer<Map?>();
      mock.setMockMethodCallHandler(audio, (call) async {
        if (call.method == 'pick') return done.future;
        if (call.method == 'importStatus') {
          return {
            'stage': '解码并加密保存',
            'totalMs': 120000,
            'processedMs': 30000,
            'background': true,
          };
        }
        if (call.method == 'cancelImport') {
          done.complete(null);
          return null;
        }
        fail(call.method);
      });
      final task = local.import();
      expect(local.importing!.title, contains('等待选择'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 320, child: ImportPanel(local.importing!)),
          ),
        ),
      );
      expect(find.text('25%'), findsOneWidget);
      expect(find.textContaining('00:30 / 02:00'), findsOneWidget);
      expect(find.textContaining('通知栏'), findsOneWidget);
      expect(find.text('取消导入'), findsOneWidget);
      await local.cancelImport();
      expect(await task, isNull);
      expect(local.busy, isFalse);
      expect(local.importing, isNull);
      expect(local.meetings, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  test('shared import commits encrypted-store metadata and requests background handover for auto mode', () async {
    final testRoot = await Directory.systemTemp.createTemp('vm_import_test');
    addTearDown(() => testRoot.delete(recursive: true));
    local.root = testRoot.path;
    local.auto = true;
    local.key = 'unit-test-only';
    mock.setMockMethodCallHandler(audio, (call) async {
      expect(call.method, 'importShare');
      expect(call.arguments['encrypted'], true);
      await Directory(call.arguments['dir']).create(recursive: true);
      expect(call.arguments['autoProcess'], isTrue);
      return {'name': '周会.M4A', 'ms': 10000};
    });
    final meeting = await local.import(shared: true);
    expect(meeting!.title, '周会');
    expect(jsonDecode(db.records[meeting.id]!)['ms'], 10000);
    expect(local.importing, isNull);
    expect(local.busy, isFalse);
    expect(db.records.toString(), isNot(contains(local.key)));
  });
  test('model selections and update opt-out persist, invalid model pair is rejected', () async {
    expect(local.asrModel, 'qwen-audio-3.1-asr-flash-filetrans');
    local.autoUpdateCheck = false;
    local.skippedRelease = '1.0.2';
    await local.setModels('qwen-audio-3.1-asr-flash', 'qwen-plus');
    final options = jsonDecode(db.records['_settings']!);
    expect(options['asrModel'], 'qwen-audio-3.1-asr-flash');
    expect(options['autoUpdateCheck'], false);
    expect(options['skippedRelease'], '1.0.2');
    await expectLater(local.setModels('bad', 'qwen-plus'), throwsException);
    expect(local.asrModel, 'qwen-audio-3.1-asr-flash');
  });
}
