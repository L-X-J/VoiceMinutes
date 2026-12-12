import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/catalog.dart';
import 'package:voiceminutes/model_settings.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  @override
  Future<void> replace(Map<String, String> records) async {}
}

void main() {
  setUp(() {
    store.db = _Memory();
    store.key = '';
    store.workspace = '';
    store.asrModel = ModelCatalog.defaultAsr;
    store.textModel = ModelCatalog.defaultText;
  });

  Future<void> press(WidgetTester t, String text) async {
    final finder = find.text(text);
    if (finder.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        finder,
        150,
        scrollable: find.byType(Scrollable).last,
      );
    }
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  testWidgets('no key previews built-in models without making requests', (
    t,
  ) async {
    var requested = false;
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (ctx, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: 1.4,
          maxScaleFactor: 1.4,
          child: child!,
        ),
        home: ModelSettingsPage(
          loadCatalog: (_, _) async {
            requested = true;
            return ModelCatalog.offline();
          },
        ),
      ),
    );
    expect(find.text('配置 API Key'), findsOneWidget);
    expect(find.textContaining('按 30 分钟会议'), findsOneWidget);
    await press(t, '语音转写（ASR）');
    expect(find.text('搜索内置模型'), findsOneWidget);
    expect(find.text(ModelCatalog.defaultAsr), findsOneWidget);
    expect(t.takeException(), isNull);
    expect(requested, isFalse);
  });

  testWidgets(
    'one whole file per task with correct privacy and length limits',
    (t) async {
      store.key = 'sk-test';
      await t.pumpWidget(
        MaterialApp(
          home: ModelSettingsPage(
            loadCatalog: (_, _) async => const ModelCatalog(
              asr: [
                ModelCatalog.flashAsr,
                ModelCatalog.understandingAsr,
                ModelCatalog.filetransAsr,
              ],
              text: [ModelCatalog.defaultText],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('推荐 · 原生区分发言人'), findsOneWidget);
      expect(find.textContaining('文件转写 · 整段最长 2 小时'), findsOneWidget);
      expect(find.textContaining('临时文件链接有效期为 48 小时'), findsOneWidget);
      expect(find.textContaining('匿名发言人和发言时间'), findsOneWidget);
      expect(find.textContaining('编号仅用于本次会议'), findsOneWidget);
      await press(t, '语音转写（ASR）');
      expect(find.text('推荐 · 原生区分发言人'), findsOneWidget);
      expect(
        t.getTopLeft(find.text(ModelCatalog.filetransAsr)).dy,
        lessThan(t.getTopLeft(find.text(ModelCatalog.flashAsr)).dy),
      );
      await press(t, ModelCatalog.flashAsr);
      expect(find.textContaining('声笺不记忆声音'), findsOneWidget);
      expect(find.textContaining('整段最长 5 分钟'), findsOneWidget);
      expect(find.textContaining('按 5 分钟会议'), findsOneWidget);
      expect(find.textContaining('48 小时'), findsNothing);
      expect(find.textContaining('录音整段提交一次，不会切分'), findsOneWidget);
      expect(find.text('推荐 · 原生区分发言人'), findsNothing);
      await press(t, '语音转写（ASR）');
      await press(t, ModelCatalog.understandingAsr);
      expect(find.textContaining('SDR 模式 · 整段最长 10 分钟'), findsOneWidget);
      expect(find.textContaining('按 10 分钟会议'), findsOneWidget);
      expect(store.asrModel, ModelCatalog.filetransAsr);
    },
  );

  testWidgets('unlisted file transcription stays selectable with a warning', (
    t,
  ) async {
    store.key = 'sk-test';
    store.asrModel = ModelCatalog.flashAsr;
    await t.pumpWidget(
      MaterialApp(
        home: ModelSettingsPage(
          loadCatalog: (_, _) async => const ModelCatalog(
            asr: [ModelCatalog.flashAsr],
            text: [ModelCatalog.defaultText],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await press(t, '语音转写（ASR）');
    expect(find.textContaining('百炼未列出'), findsWidgets);
    await press(t, ModelCatalog.filetransAsr);
    expect(find.textContaining('当前模型未出现在百炼返回的列表中'), findsOneWidget);
    expect(store.asrModel, ModelCatalog.flashAsr);
  });

  testWidgets('refresh failure is safe and empty lists remain usable', (
    t,
  ) async {
    store.key = 'sk-test-private';
    var calls = 0;
    await t.pumpWidget(
      MaterialApp(
        home: ModelSettingsPage(
          loadCatalog: (_, _) async {
            if (++calls == 1) throw StateError(store.key);
            return const ModelCatalog(asr: [], text: []);
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('无法获取模型列表'), findsOneWidget);
    expect(find.textContaining(store.key), findsNothing);
    await t.tap(find.byTooltip('刷新模型列表'));
    await t.pumpAndSettle();
    expect(calls, 2);
    expect(find.textContaining('未返回兼容的文本模型'), findsOneWidget);
    await press(t, '纪要推理（文本）');
    expect(find.text(ModelCatalog.defaultText), findsOneWidget);
  });

  testWidgets('search, preview missing prices and only persist on save', (
    t,
  ) async {
    store.key = 'sk-test-private';
    store.workspace = 'llm-demo';
    final fetch = Completer<ModelCatalog>();
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(ctx).push(
                MaterialPageRoute(
                  builder: (_) => ModelSettingsPage(
                    loadCatalog: (key, workspace) {
                      expect(key, store.key);
                      expect(workspace, store.workspace);
                      return fetch.future;
                    },
                  ),
                ),
              ),
              child: const Text('设置'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('设置'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('正在从百炼'), findsOneWidget);
    fetch.complete(
      const ModelCatalog(
        asr: [ModelCatalog.defaultAsr],
        text: [ModelCatalog.defaultText, 'qwen-flash', 'qwen-unpriced'],
      ),
    );
    await t.pumpAndSettle();
    await press(t, '纪要推理（文本）');
    await t.enterText(find.byType(TextField), 'UNPRICED');
    await t.pumpAndSettle();
    await press(t, 'qwen-unpriced');
    expect(find.text('暂无合计估价'), findsOneWidget);
    await t.scrollUntilVisible(
      find.text('暂无每分钟估价'),
      150,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('暂无每分钟估价'), findsOneWidget);
    expect(store.textModel, ModelCatalog.defaultText);
    await press(t, '纪要推理（文本）');
    await press(t, 'qwen-flash');
    await press(t, '保存模型选择');
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
    await t.pumpAndSettle();
    expect(store.textModel, 'qwen-flash');
    expect(store.asrModel, ModelCatalog.defaultAsr);
    expect(find.text('设置'), findsOneWidget);
  });
}
