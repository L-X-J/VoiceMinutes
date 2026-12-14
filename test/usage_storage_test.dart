import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/text_endpoint.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/text_service.dart';
import 'package:voiceminutes/ui/usage_details.dart';
import 'package:voiceminutes/usage.dart';
import 'package:voiceminutes/vault.dart';

Meeting _meeting() => Meeting(id: 'abc', title: '合成测试', dir: 'local/abc');
const _node = TextEndpoint(
  provider: TextProvider.custom,
  model: 'synthetic-price-version',
  baseUrl: 'https://example.invalid/private-route',
  inputPrice: 1.25,
  outputPrice: 4,
  currency: 'USD',
);

Future<void> record(Store local, Meeting m) async {
  final call = local
      .usageSession(m, MinuteMode.markdown, revision: true)
      .start(_node, UsageStage.markdown);
  call.absorb({
    'usage': {
      'prompt_tokens': 420,
      'completion_tokens': 97,
      'sensitive': 'private-fragment',
    },
    'choices': [
      {'text': 'private-answer'},
    ],
  });
  await call.finish(UsageStatus.cancelled);
  await call.finish(UsageStatus.success);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('1.1.1 row has no invented usage, duplicate IDs and other meetings do not count', () async {
    final old = _meeting().toJson()..remove('usage');
    final m = Meeting.fromJson(old, 'store');
    expect(m.usage, isEmpty);
    final local = Store();
    addTearDown(local.dispose);
    await record(local, m);
    final row = m.usage.single;
    expect(row.amount, closeTo(.000913, 1e-10));
    expect(row.stage, UsageStage.revision);
    expect(row.status, UsageStatus.cancelled);
    final restored = Meeting.fromJson({
      ...old,
      'usage': [
        row.toJson(),
        row.toJson(),
        {...row.toJson(), 'meetingId': 'other', 'id': 'elsewhere'},
      ],
    }, 'store');
    expect(restored.usage.single.toJson(), row.toJson());
    expect(restored.usage.single.price!.input, 1.25);
    final logs = jsonEncode(row.toJson());
    expect(logs, isNot(contains('private-')));
    expect(logs, isNot(contains('example.invalid')));
  });

  test('encrypted vault and VMB1 metadata keep calls, historical rates and hint preference', () async {
    final dir = await Directory.systemTemp.createTemp('vm-meter-');
    final targetDir = await Directory.systemTemp.createTemp('vm-restore-');
    addTearDown(() async {
      await dir.delete(recursive: true);
      await targetDir.delete(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({});
    final m = _meeting();
    final local = Store()
      ..db = await Vault.open(dir.path)
      ..key = 'placeholder-1'
      ..textKey = 'placeholder-2'
      ..promptHintShown = true
      ..meetings.add(m);
    addTearDown(local.dispose);
    await record(local, m);
    await local.db.close();
    final bytes = await File('${dir.path}/v1.db').readAsBytes();
    expect(latin1.decode(bytes), isNot(contains(_node.model)));
    final reopened = Store();
    await reopened.init(libraryPath: dir.path);
    addTearDown(reopened.dispose);

    expect(
      reopened.meetings.single.usage.single.toJson(),
      m.usage.single.toJson(),
    );
    expect(reopened.promptHintShown, isTrue);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? metadata;
    messenger.setMockMethodCallHandler(audio, (MethodCall call) async {
      if (call.method == 'backup') {
        metadata = call.arguments['metadata'];
        return true;
      }
      expect(call.method, 'restore');
      await Directory("${call.arguments['root']}/abc").create(recursive: true);
      return metadata;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(audio, null));
    expect(await reopened.backup('synthetic', restore: false), isTrue);
    expect(metadata, isNot(contains('placeholder')));
    expect(metadata, isNot(contains('private-')));
    await reopened.db.close();
    final target = Store()
      ..root = targetDir.path
      ..db = await Vault.open(targetDir.path);
    addTearDown(target.dispose);
    addTearDown(target.db.close);
    expect(await target.backup('synthetic', restore: true), isTrue);
    expect(
      target.meetings.single.usage.single.toJson(),
      m.usage.single.toJson(),
    );
    expect(target.promptHintShown, isFalse);
  });

  test(
    'unavailable and reported charges keep separate currencies and sources',
    () async {
      final local = Store();
      addTearDown(local.dispose);
      final m = _meeting();
      await record(local, m);
      final session = local.usageSession(m, MinuteMode.structured);
      final noData = session.start(const TextEndpoint(), UsageStage.proofread);
      await noData.finish(UsageStatus.failed);
      expect(m.usage.last.costLabel, '服务商未返回用量');
      for (final currency in ['CNY', 'USD']) {
        final billed = session.start(
          const TextEndpoint(),
          UsageStage.decisions,
        );
        billed.absorb({
          'billing': {'currency': currency, 'charged_amount': .00000008},
        });
        await billed.finish(UsageStatus.success);
      }
      final totals = UsageTotals(m.usage);
      expect(totals.amounts, hasLength(3));
      expect(totals.missing, 1);
      expect(totals.costs, contains('<¥0.000001'));
      expect(totals.costs, contains(r'US$0.000913'));
      expect(totals.costs, contains('1 次费用未知'));
    },
  );

  testWidgets(
    'usage entry expands on a large font phone and shows historical price',
    (t) async {
      await t.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final local = Store();
      addTearDown(local.dispose);
      final m = _meeting();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showUsageDetails(context, m),
                child: const Text('open'),
              ),
            ),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.35)),
            child: child!,
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('暂无历史用量记录'), findsOneWidget);
      await t.tap(find.byTooltip('关闭用量明细'));
      await t.pumpAndSettle();
      await record(local, m);
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await t.tap(find.text('对话修订 · 1 次'));
      await t.pumpAndSettle();
      expect(find.textContaining('自定义单价'), findsOneWidget);
      expect(find.textContaining('已停止'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('a price-only edit does not probe or mutate model identity', (
    t,
  ) async {
    VerifiedTextService? next;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                next = await Navigator.push<VerifiedTextService>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TextServicePage(
                      current: (endpoint: _node, secret: 'mock'),
                      bailianModel: 'qwen-plus',
                      verify: (_) => fail('unexpected model probe'),
                    ),
                  ),
                );
              },
              child: const Text('start'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('start'));
    await t.pumpAndSettle();
    final field = find.widgetWithText(TextField, '输入单价');
    await t.scrollUntilVisible(
      field,
      260,
      scrollable: find.byType(Scrollable).first,
    );
    await t.enterText(field, '2.5');
    await t.pumpAndSettle();
    await t.tap(find.text('更新单价并返回'));
    await t.pumpAndSettle();
    expect(next?.endpoint.inputPrice, 2.5);
    expect(next?.endpoint.currency, 'USD');
    expect(next?.endpoint.identity, _node.identity);
  });
}
