import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/onboarding.dart';

void main() {
  for (final theme in [Brightness.light, Brightness.dark]) {
    testWidgets('Web welcome adapts without forgetting progress in $theme', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: theme),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showBrowserWelcome(context),
                child: const Text('引导'),
              ),
            ),
          ),
        ),
      );

      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      await tap('引导');
      expect(find.text('欢迎使用声笺'), findsOneWidget);
      expect(tester.getSize(find.byType(OnboardingPage)).width, lessThan(1000));
      await tap('下一步');
      expect(find.textContaining('Markdown 文档'), findsOneWidget);
      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(OnboardingPage)), const Size(360, 800));
      expect(find.text('自定义纪要内容和格式'), findsOneWidget);
      await tap('下一步');
      expect(find.textContaining('DeepSeek'), findsOneWidget);
      await tap('下一步');
      expect(find.textContaining('仅保留在当前页面的内存'), findsOneWidget);
      await tester.tap(find.byTooltip('上一步'));
      await tester.pumpAndSettle();
      expect(find.text('按需连接 AI 服务'), findsOneWidget);
      await tap('下一步');
      await tap('开始使用');
      expect(find.byType(OnboardingPage), findsNothing);
      await tap('引导');
      await tap('跳过');
      expect(find.byType(OnboardingPage), findsNothing);
    });
  }
}
