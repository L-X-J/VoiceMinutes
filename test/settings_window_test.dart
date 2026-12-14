import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/main.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/settings.dart';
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
    store.auto = false;
    store.markdownPrompt = defaultMarkdownPrompt;
    store.defaultMinuteMode = MinuteMode.structured;
    store.meetings.clear();
  });

  final shell = find.byType(SettingsPage);
  final window = find.byKey(const ValueKey('settings-window'));
  Finder inside(Finder finder) => find.descendant(of: shell, matching: finder);

  Future<void> tap(WidgetTester t, String label) async {
    final target = find.text(label).first;
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t, Size size, {double scale = 1}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const LibraryPage(),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    expect(shell, findsOneWidget);
  }

  testWidgets(
    'wide screen retains workspace while the settings window is open',
    (t) async {
      await open(t, const Size(1024, 768));
      expect(window, findsOneWidget);
      expect(t.getSize(window).width, lessThanOrEqualTo(1024 * .9));
      expect(t.getSize(window).height, lessThanOrEqualTo(768 * .9));
      expect(t.getCenter(window), const Offset(512, 384));
      expect(find.text('会议记录'), findsOneWidget);
      await tap(t, '模型与费用');
      await tap(t, '语音转写（ASR）');
      expect(inside(find.text('搜索内置模型')), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump(const Duration(milliseconds: 30));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(shell, findsNothing);
      expect(find.text('会议记录'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'phone settings fill the screen and system back first pops the category',
    (t) async {
      await open(t, const Size(390, 844));
      expect(window, findsNothing);
      expect(
        t.getSize(inside(find.byType(Scaffold)).first),
        const Size(390, 844),
      );
      await tap(t, '纪要设置');
      expect(find.text('默认纪要模式'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('默认纪要模式'), findsNothing);
      expect(shell, findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(shell, findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'key buttons have a gap, wrap at larger type and guard typed values',
    (t) async {
      await open(t, const Size(1280, 720), scale: 1.5);
      await tap(t, '阿里云百炼');
      final save = find.widgetWithText(FilledButton, '保存到本机');
      final test = find.widgetWithText(OutlinedButton, '测试连接');
      expect(t.getRect(test).left - t.getRect(save).right, 14);
      expect(t.getRect(test).height, t.getRect(save).height);
      await t.enterText(inside(find.byType(TextField)).first, 'synthetic');
      t.view.physicalSize = const Size(320, 800);
      await t.pumpAndSettle();
      expect(t.getRect(test).top - t.getRect(save).bottom, 12);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await tap(t, '取消');
      t.view.physicalSize = const Size(1440, 900);
      await t.pumpAndSettle();
      expect(window, findsOneWidget);
      expect(
        t
            .widget<TextField>(inside(find.byType(TextField)).first)
            .controller!
            .text,
        'synthetic',
      );
      await tap(t, '模型与费用');
      await tap(t, '放弃修改');
      expect(inside(find.text('配置 API Key')), findsOneWidget);
      expect(store.key, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'mode and exact prompt survive resize, reset needs confirmation',
    (t) async {
      await open(t, const Size(1440, 900));
      await tap(t, '纪要设置');
      await tap(t, '自由 Markdown');
      final editor = inside(find.byType(TextField));
      await t.enterText(editor, '  ');
      await tap(t, '保存修改');
      expect(find.text('系统提示词不能为空'), findsOneWidget);
      expect(store.defaultMinuteMode, MinuteMode.structured);
      await t.tap(find.byTooltip('展开编辑'));
      await t.pumpAndSettle();
      const custom = '  保留原文  \n📝';
      await t.enterText(editor, custom);
      await t.pumpAndSettle();
      expect(find.text('${custom.characters.length} 字符'), findsOneWidget);
      await t.tap(find.byTooltip('关闭设置'));
      await t.pumpAndSettle();
      await tap(t, '取消');
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      expect(window, findsNothing);
      expect(t.widget<TextField>(editor).controller!.text, custom);
      await tap(t, '保存修改');
      expect(store.defaultMinuteMode, MinuteMode.markdown);
      expect(store.markdownPrompt, custom);
      await tap(t, '恢复默认提示词');
      await tap(t, '取消');
      expect(t.widget<TextField>(editor).controller!.text, custom);
      await tap(t, '恢复默认提示词');
      await tap(t, '恢复默认');
      expect(store.markdownPrompt, custom);
      expect(
        t.widget<TextField>(editor).controller!.text,
        defaultMarkdownPrompt,
      );
      await tap(t, '保存修改');
      expect(store.markdownPrompt, defaultMarkdownPrompt);
      t.view.physicalSize = const Size(1440, 900);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('关闭设置'));
      await t.pumpAndSettle();
      expect(shell, findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('纪要引导直达分类，平板键盘切换为全屏仍保留草稿', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(audio, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(audio, null));
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1024, 768);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  showMinuteSettings(Navigator.of(context).overlay!.context),
              child: const Text('前往纪要设置'),
            ),
          ),
        ),
      ),
    );
    await tap(t, '前往纪要设置');
    expect(window, findsOneWidget);
    expect(find.text('默认纪要模式'), findsOneWidget);
    await tap(t, '自由 Markdown');
    final editor = inside(find.byType(TextField));
    await t.enterText(editor, '以表格呈现决议');
    t.view.viewInsets = const FakeViewPadding(bottom: 320);
    await t.pumpAndSettle();
    expect(window, findsNothing);
    expect(t.widget<TextField>(editor).controller!.text, '以表格呈现决议');
    t.view.viewInsets = const FakeViewPadding(bottom: 210);
    await t.pumpAndSettle();
    expect(window, findsOneWidget);
    expect(t.getRect(window).bottom, lessThan(768 - 210));
    expect(t.widget<TextField>(editor).controller!.text, '以表格呈现决议');
    await t.tap(find.byTooltip('关闭设置'));
    await t.pumpAndSettle();
    await tap(t, '放弃修改');
    expect(shell, findsNothing);
    t.view.physicalSize = const Size(360, 800);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    await tap(t, '前往纪要设置');
    expect(window, findsNothing);
    expect(find.text('默认纪要模式'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
