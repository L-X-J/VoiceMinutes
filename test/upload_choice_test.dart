import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/catalog.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/settings.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  bool fail = false;
  Map<String, dynamic> settings = {};

  @override
  Future<void> replace(Map<String, String> records) async {
    if (fail) throw StateError('offline test disk full');
    settings = jsonDecode(records['_settings']!);
  }
}

void main() {
  late _Memory db;
  late Store local;
  late Meeting meeting;

  setUp(() => db = _Memory());

  void prepare() {
    local = Store()
      ..db = db
      ..auto = true
      ..key = 'sk-offline';
    meeting = Meeting(
      id: 'example',
      title: 'example',
      dir: 'none',
      ms: 3600000,
    );
    local.meetings.add(meeting);
    // Halt the actual pipeline on its first stage before a PCM read or HTTP
    // request. This covers the mode passed into run(), including auto jobs.
    local.addListener(() {
      if (local.running && meeting.stage != '准备处理会议') local.cancel();
    });
    addTearDown(local.dispose);
  }

  Future<void> press(WidgetTester t, String text) async {
    final target = find.text(text);
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester t, {
    bool resubmit = false,
    bool automatic = false,
  }) async {
    // The desktop test runner does not have Android's wake-lock implementation.
    const wakeLock =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    t.binding.defaultBinaryMessenger.setMockMessageHandler(
      wakeLock,
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(audio, (
      call,
    ) async {
      expect(call.method, 'closeAac');
      return null;
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => local.process(
                ctx,
                meeting,
                resubmit: resubmit,
                automatic: automatic,
              ),
              child: const Text('处理'),
            ),
          ),
        ),
      ),
    );
    await press(t, '处理');
  }

  test(
    'data saving is the default, persists separately and rolls back',
    () async {
      prepare();
      expect(local.compressLongAudio, isTrue);
      await local.setCompressLongAudio(false);
      expect(db.settings['compressLongAudio'], isFalse);
      expect(db.settings['encryptAudio'], isTrue);
      db.fail = true;
      await expectLater(local.setCompressLongAudio(true), throwsStateError);
      expect(local.compressLongAudio, isFalse);
      expect(local.changingUpload, isFalse);
    },
  );

  testWidgets(
    'turning off compression warns about automatic mobile data usage',
    (t) async {
      store.db = db;
      await t.pumpWidget(const MaterialApp(home: SettingsPage()));
      await press(t, '长录音压缩上传');
      expect(find.textContaining('自动处理也会使用此设置'), findsOneWidget);
      await press(t, '取消');
      expect(store.compressLongAudio, isTrue);
      await press(t, '长录音压缩上传');
      await press(t, '改用 WAV');
      expect(db.settings['compressLongAudio'], isFalse);
      expect(find.textContaining('115.2 MB/小时'), findsOneWidget);
      await press(t, '长录音压缩上传');
      expect(db.settings['compressLongAudio'], isTrue);
      expect(store.encryptAudio, isTrue);
    },
  );

  testWidgets('WAV skips compression once without changing the AAC default', (
    t,
  ) async {
    prepare();
    await open(t);
    expect(find.textContaining('约 22.0 MB'), findsOneWidget);
    expect(find.textContaining('约 115.2 MB'), findsOneWidget);
    expect(find.textContaining('已获参会人授权'), findsOneWidget);
    await press(t, '直接上传 WAV');
    await press(t, '确认处理');
    expect(
      meeting.stage,
      '获取百炼临时上传凭证',
      reason: '${meeting.status} ${meeting.error}',
    );
    expect(local.compressLongAudio, isTrue);
    expect(meeting.checkpoint.containsKey('compressLongAudio'), isFalse);
    await open(t, automatic: true);
    expect(find.byType(AlertDialog), findsNothing);
    expect(meeting.stage, startsWith('正在本机压缩'));
    await local.setCompressLongAudio(false);
    await open(t, automatic: true);
    expect(
      meeting.stage,
      '获取百炼临时上传凭证',
      reason: '${meeting.status} ${meeting.error}',
    );
  });

  testWidgets(
    'reuse existing task without format choice, re-submit with consent only',
    (t) async {
      prepare();
      meeting.checkpoint = {
        'asrModel': ModelCatalog.filetransAsr,
        'cursor': 1800000,
        'taskId': 'saved',
      };
      await open(t);
      expect(find.textContaining('不会重新上传'), findsOneWidget);
      expect(find.text('本次上传方式'), findsNothing);
      await press(t, '取消');
      await open(t, resubmit: true);
      expect(find.textContaining('可能重复计费'), findsOneWidget);
      expect(find.textContaining('约 57.6 MB'), findsOneWidget);
      await press(t, '直接上传 WAV');
      await press(t, '取消');
      expect(meeting.checkpoint['taskId'], 'saved');
      prepare();
      expect(local.compressLongAudio, isTrue);
      await local.setCompressLongAudio(false);
      await open(t, resubmit: true);
      await press(t, '压缩后上传 AAC');
      await press(t, '重新提交');
      expect(meeting.checkpoint.containsKey('taskId'), isFalse);
      expect(meeting.stage, startsWith('正在本机压缩'));
      expect(local.compressLongAudio, isFalse);
    },
  );

  testWidgets('format choice requires a new long filetrans upload', (t) async {
    prepare();
    meeting.ms = 299999;
    await open(t);
    expect(find.text('本次上传方式'), findsNothing);
    await press(t, '取消');
    meeting.ms = 300000;
    await open(t);
    expect(find.textContaining('约 9.6 MB'), findsOneWidget);
    await press(t, '取消');
    local.asrModel = ModelCatalog.flashAsr;
    await open(t);
    expect(find.text('本次上传方式'), findsNothing);
    await press(t, '取消');
    meeting.ms = 7200000;
    await open(t, automatic: true);
    expect(find.text('本次改用整场转写？'), findsOneWidget);
    expect(find.textContaining('约 230.4 MB'), findsOneWidget);
    await press(t, '取消');
    meeting.checkpoint['asrDone'] = true;
    await open(t);
    expect(find.text('本次上传方式'), findsNothing);
    await press(t, '取消');
  });

  testWidgets(
    'narrow screen can scroll both formats and confirmation messages',
    (t) async {
      prepare();
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await open(t);
      await press(t, '直接上传 WAV');
      await t.ensureVisible(find.textContaining('已获参会人授权'));
      await press(t, '取消');
      expect(t.takeException(), isNull);
    },
  );
}
