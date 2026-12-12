import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/ai/catalog.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/text_service.dart';
import 'package:voiceminutes/vault.dart';

class _Db extends Fake implements Vault {
  bool fail = false;
  Map<String, String> rows = {};
  @override
  Future<void> replace(Map<String, String> records) async {
    if (fail) throw StateError('offline');
    rows = records;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('external keys are securely bound, excluded from settings, rolled back, and deleted on switch', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = _Db();
    final local = Store()
      ..db = db
      ..key = 'test-bailian'
      ..auto = true;
    addTearDown(local.dispose);
    const a = TextEndpoint(
      provider: TextProvider.custom,
      model: 'm',
      baseUrl: 'https://one.example/v1',
    );
    const b = TextEndpoint(
      provider: TextProvider.custom,
      model: 'm',
      baseUrl: 'https://two.example/v1',
    );
    Future<void> change(TextEndpoint e, String key) => local.setModels(
      local.asrModel,
      local.textModel,
      endpoint: e,
      secret: key,
    );
    await change(a, 'example-in-memory');
    expect(local.auto, isFalse);
    expect(local.textDestination, contains('one.example'));
    expect(jsonEncode(db.rows), isNot(contains('example-in-memory')));
    final secure = await Vault.secure.readAll();
    expect(secure.values.single, contains('one.example'));
    expect(secure.values.single, contains('example-in-memory'));
    db.fail = true;
    await expectLater(change(b, 'new-example'), throwsStateError);
    expect(local.textEndpoint.identity, a.identity);
    expect(await Vault.secure.readAll(), secure);
    db.fail = false;
    await local.setModels(local.asrModel, ModelCatalog.defaultText);
    expect(local.textKey, isEmpty);
    expect(await Vault.secure.readAll(), isEmpty);
  });
  testWidgets(
    'DeepSeek official selection uses its own first model, effort, confirmation and unique key',
    (t) async {
      store.key = 'bailian-only';
      VerifiedTextService? verified;
      await t.pumpWidget(
        MaterialApp(
          home: TextServicePage(
            current: (endpoint: const TextEndpoint(), secret: ''),
            bailianModel: 'qwen-plus',
            verify: (value) async {
              verified = value;
            },
          ),
        ),
      );
      Future<void> press(String label) async {
        final f = find.text(label);
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await press('DeepSeek 官方');
      await press('高');
      await t.enterText(find.byType(TextField), 'bailian-only');
      await press('验证并返回');
      expect(find.textContaining('请填写该服务专用'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'simulated-service');
      await press('验证并返回');
      expect(verified, isNull);
      await press('开始验证');
      expect(verified?.endpoint.model, TextEndpoint.deepseekModels.first);
      expect(verified?.endpoint.effort, ThinkingEffort.high);
      expect(verified?.secret, 'simulated-service');
    },
  );
  testWidgets(
    'changing custom address invalidates the old credential before the probe',
    (t) async {
      bool called = false;
      await t.pumpWidget(
        MaterialApp(
          home: TextServicePage(
            current: (
              endpoint: const TextEndpoint(
                provider: TextProvider.custom,
                model: 'example/model',
                baseUrl: 'https://one.example/v1',
              ),
              secret: 'old-secret',
            ),
            bailianModel: 'qwen-plus',
            verify: (_) async {
              called = true;
            },
          ),
        ),
      );
      await t.enterText(find.byType(TextField).first, 'https://two.example/v1');
      await t.pumpAndSettle();
      await t.tap(find.text('验证并返回'));
      await t.pumpAndSettle();
      expect(find.textContaining('请填写该服务专用'), findsOneWidget);
      expect(called, isFalse);
      expect(find.text('old-secret'), findsNothing);
    },
  );
}
