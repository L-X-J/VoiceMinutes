import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Records extends Fake implements Vault {
  Map<String, String> rows = {};
  bool fail = false;

  @override
  Future<void> replace(Map<String, String> records) async {
    if (fail) throw StateError('disk full');
    rows = records;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const custom = '  synthetic policy A-42\n先写结论。\n';
  const document = '# Test 12345\r\n\r\n原文 \n';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Meeting m;
  late Store local;
  late _Records db;

  setUp(() {
    db = _Records();
    local = Store()..db = db;
    m = Meeting(id: 'new1', title: '合成周报', dir: 'local/new1', ms: 15000);
    local.meetings.add(m);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(audio, null);
    local.dispose();
  });

  test(
    'v1.1.0 rows default to structured even after changing preferences',
    () async {
      final source = m.toJson()
        ..removeWhere(
          (k, _) => k.startsWith('minuteMode') || k.startsWith('markdown'),
        );
      source['checkpoint'] = {'cursor': 0, 'taskId': 'offline'};
      source['minutes'] = {'summary': 's'};
      final old = Meeting.fromJson(source, 'library');
      await local.setMinuteSettings(MinuteMode.markdown, custom);
      expect(local.modeFor(old), MinuteMode.structured);
      expect(local.modeFor(m), MinuteMode.markdown);
      expect(old.checkpoint, source['checkpoint']);
      expect(old.markdown, isEmpty);
      expect(old.markdownRevisions, isEmpty);
      final again = Meeting.fromJson(old.toJson(), 'library');
      expect(again.toJson(), old.toJson());
      expect(
        () => Meeting.fromJson({
          ...source,
          'markdownRevisions': [{}],
        }, 'library'),
        throwsFormatException,
      );
    },
  );

  test(
    'prompt, history and mode survive real encrypted SQLite reopen',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp('vm-doc-');
      addTearDown(() => temp.delete(recursive: true));
      Future<Store> open() async {
        final library = Store();
        await library.init(libraryPath: temp.path);
        return library;
      }

      final first = await open();
      expect(first.defaultMinuteMode, MinuteMode.structured);
      first.meetings.add(m);
      await first.setMinuteSettings(MinuteMode.markdown, custom);
      await first.replaceMarkdown(m, document);
      await first.replaceMinutes(m, {'summary': 'first'});
      await first.replaceMarkdown(m, 'edited');
      await first.replaceMinutes(m, {'summary': 'second'});
      m.markTranscriptChanged();
      m
        ..status = 'processing'
        ..stage = '纪要已生成'
        ..progress = 1
        ..minuteMode = MinuteMode.markdown;
      await first.save();
      await first.db.close();
      first.dispose();
      final bytes = latin1.decode(
        await File('${temp.path}/v1.db').readAsBytes(),
      );
      expect(bytes, isNot(contains('synthetic policy')));
      expect(bytes, isNot(contains('Test 12345')));
      final second = await open();
      final loaded = second.meetings.single;
      expect(loaded.status, 'ready');
      expect(loaded.markdown, 'edited');
      expect(loaded.markdownRevisions.single['markdown'], document);
      expect(loaded.minutesStale && loaded.markdownStale, isTrue);
      expect(loaded.revisions.single['minutes']['summary'], 'first');
      expect(second.defaultMinuteMode, MinuteMode.markdown);
      expect(second.markdownPrompt, custom);
      await second.setMinuteSettings(
        MinuteMode.structured,
        defaultMarkdownPrompt,
      );
      await second.db.close();
      second.dispose();
      final last = await open();
      expect(last.defaultMinuteMode, MinuteMode.structured);
      expect(last.markdownPrompt, defaultMarkdownPrompt);
      await last.db.close();
      last.dispose();
    },
  );

  test(
    'atomic changes reject blank prompts, blank documents and storage failure',
    () async {
      await local.setMinuteSettings(MinuteMode.markdown, custom);
      await local.replaceMarkdown(m, document);
      await expectLater(
        local.setMinuteSettings(MinuteMode.structured, '  \n'),
        throwsFormatException,
      );
      await expectLater(
        local.replaceMarkdown(m, '  \n'),
        throwsFormatException,
      );
      db.fail = true;
      await expectLater(
        local.setMinuteSettings(MinuteMode.structured, 'alternate'),
        throwsStateError,
      );
      await expectLater(
        local.replaceMarkdown(m, 'alternate'),
        throwsStateError,
      );
      expect(local.markdownPrompt, custom);
      expect(local.defaultMinuteMode, MinuteMode.markdown);
      expect(m.markdown, document);
      expect(m.markdownRevisions, isEmpty);
      db.fail = false;
      for (var i = 0; i < 15; i++) {
        await local.replaceMarkdown(m, 'edit $i');
      }
      expect(m.markdownRevisions.length, 10);
      expect(m.markdownRevisions.last['markdown'], 'edit 4');
      expect(m.revisions, isEmpty);
    },
  );

  test('VMB1 metadata excludes secrets and merges preferences only into unconfigured devices', () async {
    final temp = await Directory.systemTemp.createTemp('vm-restore-');
    addTearDown(() => temp.delete(recursive: true));
    String? metadata;
    messenger.setMockMethodCallHandler(audio, (call) async {
      if (call.method == 'backup') {
        metadata = call.arguments['metadata'];
        return true;
      }
      expect(call.method, 'restore');
      await Directory("${call.arguments['root']}/new1").create(recursive: true);
      return metadata;
    });
    local.key = 'secret-placeholder';
    local.textKey = 'external-placeholder';
    await local.setMinuteSettings(MinuteMode.markdown, custom);
    await local.replaceMarkdown(m, 'previous');
    await local.replaceMarkdown(m, document);
    await local.backup('synthetic-only', restore: false);
    expect(metadata, isNot(contains('placeholder')));
    final target = Store()
      ..db = db
      ..root = temp.path;
    addTearDown(target.dispose);
    db.fail = true;
    await expectLater(
      target.backup('synthetic-only', restore: true),
      throwsStateError,
    );
    expect(target.meetings, isEmpty);
    expect(target.markdownPrompt, defaultMarkdownPrompt);
    db.fail = false;
    await target.backup('synthetic-only', restore: true);
    expect(target.markdownPrompt, custom);
    expect(target.defaultMinuteMode, MinuteMode.markdown);
    expect(target.meetings.single.markdown, document);
    expect(
      target.meetings.single.markdownRevisions.single['markdown'],
      'previous',
    );
    await target.setMinuteSettings(MinuteMode.structured, 'local');
    await target.backup('synthetic-only', restore: true);
    expect(target.markdownPrompt, 'local');
    expect(target.meetings.length, 1);
  });

  testWidgets(
    'per-meeting selection and fee refresh require confirmation, never change default',
    (t) async {
      local.key = 'offline-only';
      const wakeLock =
          'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
      messenger.setMockMessageHandler(
        wakeLock,
        (_) async => const StandardMessageCodec().encodeMessage([null]),
      );
      // Stop on the first checkpoint before any cloud request.
      local.addListener(() {
        if (local.running && m.checkpoint.isNotEmpty) local.cancel();
      });
      await t.pumpWidget(const MaterialApp(home: Scaffold()));
      final context = t.element(find.byType(Scaffold));
      Future<void> press(String label) async {
        await t.ensureVisible(find.text(label));
        await t.pumpAndSettle();
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }

      final cancel = local.process(context, m);
      await t.pumpAndSettle();
      await press('自由 Markdown');
      expect(find.textContaining('预计输出'), findsOneWidget);
      expect(find.textContaining('发言人显示名'), findsOneWidget);
      expect(find.textContaining('推理强度'), findsOneWidget);
      await press('取消');
      await cancel;
      expect(m.minuteModeConfirmed, isFalse);
      expect(m.checkpoint, isEmpty);
      final accepted = local.process(context, m);
      await t.pumpAndSettle();
      await press('自由 Markdown');
      await press('确认处理');
      await accepted;
      expect(local.defaultMinuteMode, MinuteMode.structured);
      expect(local.modeFor(m), MinuteMode.markdown);
      expect(m.minuteModeConfirmed, isTrue);
      expect(m.markdown, isEmpty);
      expect(m.status, 'failed');
      expect(
        Meeting.fromJson(jsonDecode(db.rows[m.id]!), 'root').minuteMode,
        MinuteMode.markdown,
      );
    },
  );
}
