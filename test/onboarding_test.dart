import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/main.dart';
import 'package:voiceminutes/onboarding.dart';
import 'package:voiceminutes/settings.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  final saved = <Map<String, dynamic>>[];

  @override
  Future<void> replace(Map<String, String> records) async {
    saved.add(jsonDecode(records['_settings']!));
  }
}

void main() {
  testWidgets('skip and finish persist once, replay leaves settings intact', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(380, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(audio, (
      call,
    ) async {
      calls.add(call.method);
      return null;
    });
    final memory = _Memory();
    store.db = memory;
    store.autoUpdateCheck = false;

    Future<void> enterApp() async {
      await tester.pumpWidget(const ProviderScope(child: SizedBox.shrink()));
      await tester.pumpWidget(const ProviderScope(child: VoiceMinutes()));
      await tester.pumpAndSettle();
    }

    for (final skip in [true, false]) {
      store.onboarded = false;
      await enterApp();
      expect(find.byType(OnboardingPage), findsOneWidget);
      expect(find.byType(LibraryPage), findsNothing);
      if (!skip) {
        await tester.tap(find.text('下一步'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('下一步'));
        await tester.pumpAndSettle();
        expect(find.textContaining('计费'), findsOneWidget);
      }
      await tester.tap(find.text(skip ? '跳过' : '开始使用'));
      await tester.pumpAndSettle();
      expect(store.onboarded, isTrue);
      expect(memory.saved.last['onboarded'], isTrue);
      expect(memory.saved.last['notice'], isFalse);
      expect(memory.saved.last['auto'], isFalse);
      expect(find.byType(LibraryPage), findsOneWidget);
      await enterApp();
      expect(find.byType(OnboardingPage), findsNothing);
      expect(find.byType(LibraryPage), findsOneWidget);
    }
    expect(calls, isEmpty);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('新手引导'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('新手引导'));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingPage), findsOneWidget);
    await tester.tap(find.text('跳过'));
    await tester.pumpAndSettle();
    expect(find.text('新手引导'), findsOneWidget);
    expect(memory.saved, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('swipe, previous and system back move between guide pages', (
    tester,
  ) async {
    var finishes = 0;
    await tester.pumpWidget(
      MaterialApp(home: OnboardingPage(onFinish: () => finishes++)),
    );
    await tester.fling(find.byType(PageView), const Offset(-360, 0), 900);
    await tester.pumpAndSettle();
    expect(find.text('把讨论整理成纪要'), findsOneWidget);
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('把讨论整理成纪要'), findsOneWidget);
    await tester.tap(find.byTooltip('上一步'));
    await tester.pumpAndSettle();
    expect(find.text('录下讨论，标记重点'), findsOneWidget);
    expect(finishes, 0);
  });

  testWidgets(
    'narrow and landscape layouts allow large text and reduced motion',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final size in [const Size(320, 568), const Size(640, 320)]) {
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(size),
            theme: appTheme(Brightness.dark),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: true,
                textScaler: const TextScaler.linear(1.6),
              ),
              child: child!,
            ),
            home: OnboardingPage(onFinish: () {}),
          ),
        );
        await tester.pumpAndSettle();
        for (final target in [1, 2]) {
          await tester.tap(find.text('下一步'));
          await tester.pump();
          final view = tester.widget<PageView>(find.byType(PageView));
          expect(view.controller!.page, target);
        }
        expect(find.text('开始使用').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );
}
