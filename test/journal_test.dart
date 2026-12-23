import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/offline_models.dart';
import 'package:voiceminutes/journal/entry.dart';
import 'package:voiceminutes/journal/journal.dart';
import 'package:voiceminutes/journal/page.dart';
import 'package:voiceminutes/journal/speech.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Gate implements SpeechGate {
  Speech? buffered;
  bool closed = false;
  @override
  List<Speech> add(Uint8List pcm, DateTime start, String? place) {
    if (pcm.first != 0) buffered = (pcm: pcm, start: start, place: place);
    return [];
  }

  @override
  List<Speech> finish() {
    final last = buffered;
    buffered = null;
    return [?last];
  }

  @override
  void close() {
    closed = true;
  }
}

class _Decoder implements LocalDecoder {
  int calls = 0;
  bool fail = false;
  Completer<void>? blocked;
  final entered = Completer<void>();
  @override
  Future<String> decode(Uint8List pcm) async {
    calls++;
    if (!entered.isCompleted) entered.complete();
    if (fail) throw StateError('offline');
    if (blocked != null) await blocked!.future;
    return '决定周五交付。明天提醒小李。';
  }

  @override
  void close() {}
}

class _Library extends Store {
  final gate = _Gate();
  final decoder = _Decoder();
  @override
  Journal get journal => _journal;
  late final _journal = Journal(
    this,
    makeGate: () async => gate,
    makeDecoder: () async => decoder,
  );
}

Future<void> settle(Journal journal) async {
  if (!journal.decoding) return;
  final done = Completer<void>();
  void check() {
    if (!journal.decoding && !done.isCompleted) done.complete();
  }

  journal.addListener(check);
  await done.future.timeout(const Duration(seconds: 5));
  journal.removeListener(check);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final start = DateTime(2025, 7, 8, 9, 32);
  const day = '2025-07-08';

  test('night catch-up uses the capture day and deduplicates excerpts', () {
    final state = Store();
    final journal = state.journal;
    final first = VoiceClip(newId(), start, 2300, null, text: '已确认发布。明天记得取货。');
    final second = VoiceClip(
      newId(),
      start.add(const Duration(minutes: 15)),
      1000,
      null,
      text: '已确认发布。',
    );
    final third = VoiceClip(
      newId(),
      DateTime(2025, 7, 9),
      1000,
      null,
      text: '下周再聊。',
    );
    journal.restore({
      for (final c in [second, first, third])
        '_clip_${c.id}': jsonDecode(c.encode()),
    });
    expect(journal.refresh(DateTime(2025, 7, 8, 20, 59)), false);
    expect(journal.refresh(DateTime(2025, 7, 8, 21)), true);
    final digest = journal.summaries[day]!;
    expect(digest, contains('09:32  已确认发布。'));
    expect(digest, isNot(contains('09:47')));
    expect(digest, contains('可能的待办'));
    expect(digest, isNot(contains('下周')));
    expect(journal.refresh(DateTime(2025, 7, 8, 23)), false);
    expect(journal.refresh(DateTime(2025, 7, 10, 8)), true);
    expect(journal.summaries['2025-07-09'], contains('下周再聊'));
    state.dispose();
  });

  test('a long morning conversation leaves room for later decisions', () {
    final clips = [
      for (var i = 0; i < 20; i++)
        VoiceClip(
          newId(),
          start.add(Duration(minutes: i)),
          1000,
          null,
          text: '项目第 $i 次评审已确认完成。',
        ),
      VoiceClip(
        newId(),
        DateTime(2025, 7, 8, 18, 30),
        1000,
        null,
        text: '决定延期。',
      ),
    ];
    final summary = summarizeDay(clips);
    expect(summary, contains('18:30  决定延期。'));
    expect(summary.split('\n'), hasLength(7));
  });

  group('daily capture', () {
    late _Library state;
    late Journal journal;
    late List<String> calls;
    late List<Map<String, Object?>> chunks;
    late String mic;
    late Directory root;
    late bool failSave;
    final pcm = Uint8List(32000)..first = 12;
    Map<String, Object?> chunk({bool silent = false, int epoch = 0}) => {
      'pcm': silent ? Uint8List(32000) : pcm,
      'start': start.millisecondsSinceEpoch + epoch * 60000,
      'epoch': epoch,
      'lat': 31.23456,
      'lon': 121.4589,
    };
    setUp(() async {
      root = await Directory.systemTemp.createTemp();
      state = _Library()
        ..root = root.path
        ..auto = true
        ..db = Vault(
          NativeDatabase.memory(),
          await AesGcm.with256bits().newSecretKey(),
        );
      journal = state.journal;
      await state.save();
      offlineModels.state = ModelState.ready;
      calls = [];
      chunks = [];
      mic = 'idle';
      failSave = false;
      messenger.setMockMethodCallHandler(audio, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'start':
            expect(call.arguments['journal'], true);
            expect(call.arguments['encrypted'], true);
            mic = 'recording';
          case 'stop':
            mic = 'idle';
          case 'pause':
            mic = 'paused';
          case 'resume':
            mic = 'recording';
          case 'journalDrain':
            final ready = chunks;
            chunks = [];
            return {'ms': 1000, 'state': mic, 'chunks': ready};
          case 'journalSave':
            if (failSave) throw PlatformException(code: 'disk');
            expect(call.arguments['pcm'], pcm);
            await Directory(call.arguments['dir']).create();
          case 'recover':
            if (failSave) throw PlatformException(code: 'locked');
            return 1000;
          case 'read':
            return pcm;
          case 'backup':
            expect(call.arguments['dirs'], isEmpty);
            final data = jsonDecode(call.arguments['metadata']);
            expect(data['meetings'], isEmpty);
            expect(data.keys, unorderedEquals(['version', 'meetings']));
            return true;
          case 'ack':
            break;
          default:
            fail('unexpected platform call ${call.method}');
        }
        return null;
      });
    });
    tearDown(() async {
      await settle(journal);
      messenger.setMockMethodCallHandler(audio, null);
      await state.db.close();
      state.dispose();
      offlineModels.state = ModelState.inspecting;
      await root.delete(recursive: true);
    });

    test(
      'restart publishes a committed file and finishes interrupted deletes',
      () async {
        final clip = VoiceClip(newId(), start, 1000, '31.23, 121.46');
        final removed = newId();
        await Directory('${root.path}/$removed').create();
        await state.saveJournal({
          '_writing_${clip.id}': clip.encode(),
          '_deleting': jsonEncode([removed, '../outside']),
        });
        final before = await state.db.readAll();
        journal.restore(before);
        await journal.recover();
        await state.save();
        expect(root.listSync(), isEmpty);
        expect(journal.clips.single.start, start);
        final rows = await state.db.readAll();
        expect(rows.keys, unorderedEquals(['_settings', '_clip_${clip.id}']));
        journal.maintain();
        await settle(journal);
        expect(journal.clips.single.text, isNotEmpty);
        expect(state.decoder.calls, 1);
      },
    );

    test('failed authenticated read never discards the pending file', () async {
      final clip = VoiceClip(newId(), start, 1000, null);
      final dir = await Directory(journal.path(clip)).create();
      failSave = true;
      journal.restore({'_writing_${clip.id}': jsonDecode(clip.encode())});
      await journal.recover();
      expect(dir.existsSync(), true);
      expect(journal.clips.single.failed, true);
    });

    test(
      'silence creates no file and no meeting, microphone is exclusive',
      () async {
        await journal.start(location: false);
        await state.start();
        chunks.add(chunk(silent: true));
        await journal.control('stop');
        expect(calls, ['start', 'stop', 'journalDrain', 'ack']);
        expect(state.meetings, isEmpty);
        expect(journal.clips, isEmpty);
        expect(state.gate.closed, true);
        expect(state.running, false);
      },
    );

    test(
      'a recreated activity stops and acknowledges an orphan session',
      () async {
        mic = 'recording';
        await state.syncMic({'state': mic, 'journal': true});
        expect(calls, ['stop', 'ack']);
        expect(journal.active, false);
        expect(journal.error, contains('中断'));
        expect(state.meetings, isEmpty);
        calls.clear();
        await state.syncMic({'state': 'idle', 'journal': true});
        expect(calls, ['ack']);
      },
    );

    test(
      'deleting during recognition never republishes the transcript',
      () async {
        final waiting = Completer<void>();
        state.decoder.blocked = waiting;
        await journal.start(location: true);
        chunks.add(chunk());
        await journal.control('stop');
        try {
          await state.decoder.entered.future.timeout(
            const Duration(seconds: 5),
          );
          expect(journal.decoding, true);
          expect(state.decoder.calls, 1);
          await journal.delete(journal.clips.toList());
        } finally {
          waiting.complete();
        }
        await settle(journal);
        expect(journal.clips, isEmpty);
        expect(journal.summaries, isEmpty);
        expect(root.listSync(), isEmpty);
        expect((await state.db.readAll()).keys, ['_settings']);
      },
    );

    test(
      'pause seals speech, notification stop drains tail, ASR stays local',
      () async {
        await journal.start(location: true);
        chunks.add(chunk());
        await journal.control('pause');
        await settle(journal);
        expect(journal.paused, true);
        expect(journal.clips.single.place, '31.23, 121.46');
        expect(journal.clips.single.start, start);
        expect(journal.clips.single.ms, 1000);
        expect(journal.summaries[day], contains('明天提醒小李'));
        await journal.control('resume');
        chunks.add(chunk(epoch: 1));
        mic = 'idle';
        await journal.poll();
        await settle(journal);
        expect(journal.active, false);
        expect(state.decoder.calls, 2);
        expect(state.meetings, isEmpty);
        expect(journal.clips.last.time, '09:33');
        expect(await state.backup('test-only', restore: false), true);
        final records = await state.db.readAll();
        final saved = Store();
        saved.journal.restore(records);
        expect(records.keys, ['_settings']);
        expect(saved.journal.clips.last.text, contains('决定周五交付'));
        expect(saved.journal.summaries, journal.summaries);
        saved.dispose();
        await journal.delete(journal.clips.toList());
        expect(journal.summaries, isEmpty);
        expect(root.listSync(), isEmpty);
        expect((await state.db.readAll()).keys, ['_settings']);
      },
    );

    test('opt-out discards coordinates, failure is retryable without cloud fallback', () async {
      state.decoder.fail = true;
      await journal.start(location: false);
      chunks.add(chunk());
      await journal.control('stop');
      await settle(journal);
      final clip = journal.clips.single;
      expect(clip.place, isNull);
      expect(clip.failed, true);
      expect(clip.text, isNull);
      state.decoder.fail = false;
      await journal.retry(clip);
      await settle(journal);
      expect(clip.failed, false);
      expect(clip.text, isNotEmpty);
      expect(state.decoder.calls, 2);
    });

    test(
      'disk error shuts down the microphone and preserves earlier clips',
      () async {
        await journal.start(location: false);
        chunks.add(chunk());
        await journal.control('pause');
        await settle(journal);
        await journal.control('resume');
        failSave = true;
        chunks.add(chunk(epoch: 1));
        await journal.control('pause');
        expect(mic, 'idle');
        expect(journal.active, false);
        expect(journal.error, contains('中断'));
        expect(journal.clips, hasLength(1));
      },
    );
  });

  testWidgets('model setup explains the local-only path even when auto is on', (
    tester,
  ) async {
    final auto = store.auto;
    final previous = offlineModels.state;
    addTearDown(() {
      store.auto = auto;
      offlineModels.state = previous;
    });
    store.auto = true;
    offlineModels.state = ModelState.idle;
    await tester.pumpWidget(const MaterialApp(home: JournalPage()));
    await tester.tap(find.text('准备离线转写模型'));
    await tester.pumpAndSettle();
    expect(find.textContaining('每日记录只使用本机转写'), findsOneWidget);
    expect(find.textContaining('新录音仍可能上传'), findsNothing);
    expect(find.text('使用 Wi-Fi 下载'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(store.journal.active, false);
  });

  testWidgets('small screen requires consent and location defaults off', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    offlineModels.state = ModelState.ready;
    await tester.pumpWidget(const MaterialApp(home: JournalPage()));
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      false,
    );
    await tester.tap(find.text('开始长录音'));
    await tester.pumpAndSettle();
    expect(find.text('已获同意，开始'), findsOneWidget);
    expect(store.journal.active, false);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.journal.active, false);
    offlineModels.state = ModelState.inspecting;
  });
}
