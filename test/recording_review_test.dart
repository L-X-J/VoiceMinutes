import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/recorder.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  Map<String, String> rows = {};
  bool failSave = false;
  @override
  Future<void> replace(Map<String, String> records) async {
    if (failSave) throw const FileSystemException();
    rows = records;
  }
}

class _Clip extends Fake implements Directory {
  bool deleted = false;
  @override
  Future<bool> exists() async => !deleted;
  @override
  Future<Directory> delete({bool recursive = false}) async {
    expectSync(recursive, isTrue);
    deleted = true;
    return this;
  }
}

void main() {
  final probe = File('assets/probe.wav').readAsBytesSync().sublist(44);
  late Meeting meeting;
  late _Memory memory;
  late _Clip clip;
  late Store local;
  late BuildContext context;
  late Future<bool> decision;
  late List<String> calls;
  late bool speaking, broken, stopped;

  setUp(() {
    speaking = true;
    broken = stopped = false;
    calls = [];
    memory = _Memory();
    clip = _Clip();
    meeting =
        Meeting(id: 'example', title: '周例会', dir: 'none/example', ms: 59999)
          ..pendingReview = true
          ..marks = [3500];
  });

  Future<void> prepare(WidgetTester t) async {
    local = Store()
      ..db = memory
      ..auto = true
      ..key = 'offline';
    local.meetings.add(meeting);
    addTearDown(local.dispose);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(audio, (
      call,
    ) async {
      calls.add(call.method);
      switch (call.method) {
        case 'read':
          if (broken) return Uint8List(0);
          final int size =
              (call.arguments['end'] - call.arguments['start']) * 32;
          final pcm = Uint8List(size);
          if (speaking) pcm.setAll(0, probe);
          return pcm;
        case 'status':
        case 'stop':
          return {
            'dir': meeting.dir,
            'ms': meeting.ms,
            'level': 0,
            'state': call.method == 'stop' || stopped ? 'idle' : 'recording',
          };
        case 'ack':
          return null;
        default:
          fail('unexpected audio method ${call.method}');
      }
    });
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    context = t.element(find.byType(Scaffold));
  }

  Future<void> review(WidgetTester t, {bool automatic = true}) async {
    await prepare(t);
    decision = IOOverrides.runZoned(
      () => reviewRecording(
        context,
        meeting,
        automatic: automatic,
        library: local,
      ),
      createDirectory: (path) {
        expectSync(path, meeting.dir);
        return clip;
      },
    );
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, String text) async {
    final target = find.text(text).last;
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Meeting restored() =>
      Meeting.fromJson(jsonDecode(memory.rows[meeting.id]!), 'none');

  testWidgets('59.999 s needs a choice, archiving is durable and local', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await review(t);
    expect(find.textContaining('不足 1 分钟'), findsOneWidget);
    expect(find.textContaining(local.textDestination), findsOneWidget);
    expect(meeting.pendingReview, isTrue);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(meeting.pendingReview, isTrue);
    await press(t, '仅本机存档');
    expect(memory.rows, isNotEmpty);
    expect(await decision, isFalse);
    final saved = restored();
    expect(saved.archived, isTrue);
    expect(saved.pendingReview, isFalse);
    expect(saved.marks, [3500]);
    expect(clip.deleted, isFalse);
    await local.process(context, meeting, automatic: true);
    expect(calls, ['read']);
    expect(t.takeException(), isNull);
  });

  testWidgets('automatic short speech needs affirmative save first', (t) async {
    await review(t);
    await local.process(context, meeting, automatic: true);
    expect(calls, ['read']);
    expect(meeting.pendingReview, isTrue);
    await press(t, '保存并自动转写');
    expect(await decision, isTrue);
    expect(restored().pendingReview, isFalse);
    expect(restored().quiet, isFalse);
    expect(restored().archived, isFalse);
  });

  testWidgets('failed persistence leaves the decision pending', (t) async {
    await review(t);
    memory.failSave = true;
    final check = expectLater(decision, throwsA(isA<FileSystemException>()));
    await press(t, '仅本机存档');
    await check;
    expect(meeting.pendingReview, isTrue);
    expect(meeting.archived, isFalse);
    expect(clip.deleted, isFalse);
  });

  testWidgets('one minute of speech retains the normal automatic flow', (
    t,
  ) async {
    meeting.ms = 60000;
    await review(t);
    expect(memory.rows, isNotEmpty);
    expect(await decision, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    expect(restored().pendingReview, isFalse);
    expect(restored().quiet, isFalse);
  });

  testWidgets(
    'recovered short recordings can be saved without automatic upload',
    (t) async {
      await review(t, automatic: false);
      expect(find.textContaining('不会自动上传'), findsOneWidget);
      await press(t, '保存到会议库');
      expect(memory.rows, isNotEmpty);
      expect(await decision, isTrue);
      expect(restored().pendingReview, isFalse);
      expect(restored().archived, isFalse);
      expect(calls, ['read']);
    },
  );

  testWidgets(
    'quiet long recordings require manual consent even after saving',
    (t) async {
      speaking = false;
      meeting.ms = 180000;
      await review(t);
      expect(find.textContaining('未检测到明显人声'), findsOneWidget);
      expect(find.textContaining('不足 1 分钟'), findsNothing);
      await press(t, '保存到会议库');
      expect(memory.rows, isNotEmpty);
      expect(await decision, isTrue);
      expect(restored().quiet, isTrue);
      await local.process(context, meeting, automatic: true);
      expect(find.byType(AlertDialog), findsNothing);
      final prompt = local.process(context, meeting);
      await t.pumpAndSettle();
      expect(find.textContaining('明显人声'), findsOneWidget);
      await press(t, '取消');
      await prompt;
      expect(calls.every((method) => method == 'read'), isTrue);
      expect(meeting.status, 'local');
    },
  );

  testWidgets(
    'inconclusive reads preserve the recording and block automatic ASR',
    (t) async {
      broken = true;
      await review(t);
      expect(find.textContaining('暂时无法检查录音'), findsOneWidget);
      await press(t, '保存到会议库');
      expect(memory.rows, isNotEmpty);
      expect(await decision, isTrue);
      expect(restored().quiet, isTrue);
      expect(calls, ['read']);
    },
  );

  testWidgets(
    'discarding a silent clip requires a second explicit confirmation',
    (t) async {
      speaking = false;
      await review(t);
      expect(find.textContaining('未检测到明显人声'), findsOneWidget);
      await press(t, '放弃录音');
      expect(find.textContaining('永久删除'), findsOneWidget);
      await press(t, '取消');
      expect(local.meetings, [meeting]);
      expect(meeting.pendingReview, isTrue);
      expect(clip.deleted, isFalse);
      await press(t, '放弃录音');
      await press(t, '放弃录音');
      expect(clip.deleted, isTrue);
      expect(await decision, isFalse);
      expect(local.meetings, isEmpty);
    },
  );

  testWidgets(
    'app and notification stops each return a single pending recording',
    (t) async {
      await prepare(t);
      store.db = memory;
      store.meetings.add(meeting);
      for (final fromNotification in [false, true]) {
        calls.clear();
        store.recording = meeting
          ..pendingReview = false
          ..status = 'recording';
        store.micState = 'recording';
        final result = Navigator.push<Meeting>(
          context,
          MaterialPageRoute(builder: (_) => const RecorderPage()),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        if (fromNotification) {
          stopped = true;
          await t.pump(const Duration(milliseconds: 160));
        } else {
          await t.ensureVisible(find.byIcon(Icons.stop_rounded));
          await t.tap(find.byIcon(Icons.stop_rounded));
        }
        await t.pumpAndSettle();
        expect(store.recording, isNull);
        expect(await result, same(meeting));
        expect(restored().pendingReview, isTrue);
        expect(calls.where((s) => s == 'ack'), hasLength(1));
        expect(
          calls.where((s) => s == 'stop'),
          hasLength(fromNotification ? 0 : 1),
        );
        expect(t.takeException(), isNull);
      }
    },
  );
}
