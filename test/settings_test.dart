import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/settings.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _SettingsMemory extends Fake implements Vault {
  @override
  Future<void> replace(Map<String, String> records) async {}
}

void main() {
  setUp(() {
    store.db = _SettingsMemory();
    store.key = '';
    store.workspace = '';
    store.auto = false;
    store.profiles.clear();
    store.theme = ThemeMode.system;
  });

  Widget app() => MaterialApp(
    home: const SettingsPage(),
    routes: {'/key': (_) => const KeyPage()},
  );

  Future<void> press(WidgetTester tester, String text) async {
    final finder = find.text(text);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('existing key never prefilled and probes require consent', (
    tester,
  ) async {
    store.key = 'sk-never-reveal';
    await tester.pumpWidget(app());
    await press(tester, '阿里云百炼');
    expect(find.text('sk-never-reveal'), findsNothing);
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text,
      isEmpty,
    );
    await press(tester, '测试连接');
    expect(find.text('测试两个模型？'), findsOneWidget);
    await press(tester, '取消');
    expect(store.key, 'sk-never-reveal');
  });

  testWidgets(
    'rejects empty API key and untrusted hosts before contacting a service',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: KeyPage()));
      await press(tester, '保存到本机');
      expect(find.textContaining('有效的 API Key'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'sk-demo');
      await press(tester, '业务空间 ID（可选）');
      await tester.enterText(
        find.byType(TextField).last,
        'https://evil.example/',
      );
      await press(tester, '测试连接');
      expect(find.textContaining('以 llm- 开头'), findsOneWidget);
      expect(find.text('测试两个模型？'), findsNothing);
    },
  );

  testWidgets('automatic upload requires consent and can be turned off', (
    tester,
  ) async {
    store.key = 'sk-test';
    await tester.pumpWidget(app());
    await press(tester, '自动转写与生成纪要');
    expect(store.auto, isFalse);
    await press(tester, '同意并开启');
    expect(store.auto, isTrue);
    await press(tester, '自动转写与生成纪要');
    expect(store.auto, isFalse);
  });

  testWidgets(
    'sample deletion requires confirmation and preserves other samples',
    (tester) async {
      store.profiles['测试人'] = [
        [0.2],
        [0.6],
      ];
      await tester.pumpWidget(app());
      await press(tester, '声纹管理');
      await press(tester, '测试人');
      await tester.tap(find.byTooltip('删除样本 1'));
      await tester.pumpAndSettle();
      expect(store.profiles['测试人'], hasLength(2));
      await press(tester, '删除');
      expect(store.profiles['测试人'], [
        [0.6],
      ]);
    },
  );

  testWidgets('weak backup passwords do not open a file picker', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await press(tester, '创建加密备份');
    await tester.enterText(find.byType(TextField).first, 'short');
    await press(tester, '选择保存位置');
    expect(find.text('密码至少 12 位'), findsOneWidget);
    expect(find.text('两次输入的密码不同'), findsOneWidget);
  });

  testWidgets('key onboarding fits a narrow viewport in dark mode', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: 1.4,
          maxScaleFactor: 1.4,
          child: child!,
        ),
        home: const KeyPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('查看官方图文教程'),
      280,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
  });
}
