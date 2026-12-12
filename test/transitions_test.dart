import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/transitions.dart';

void main() {
  testWidgets('page changes animate, edits keep the current page in place', (
    tester,
  ) async {
    Widget app(int page, String label, {bool reduce = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: PageSwitch(
          child: Center(key: ValueKey(page), child: Text(label)),
        ),
      ),
    );

    await tester.pumpWidget(app(0, '首页'));
    await tester.pumpWidget(app(1, '搜索'));
    await tester.pump(const Duration(milliseconds: 70));
    expect(find.text('首页'), findsOneWidget);
    final entering = tester.getCenter(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('首页'), findsNothing);
    final resting = tester.getCenter(find.text('搜索'));
    expect(entering.dy, greaterThan(resting.dy));
    await tester.pumpWidget(app(1, '修改'));
    expect(tester.getCenter(find.text('修改')), resting);
    await tester.pumpWidget(app(1, '修改', reduce: true));
    await tester.pumpWidget(app(0, '首页', reduce: true));
    expect(tester.getCenter(find.text('首页')), resting);
    expect(find.text('修改'), findsNothing);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final reduce in [true, false]) {
      testWidgets(
        '$platform route transition and back (reduce motion: $reduce)',
        (tester) async {
          final key = GlobalKey<NavigatorState>();
          const detail = Key('detail');
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                platform: platform,
                pageTransitionsTheme: appPageTransitions,
              ),
              navigatorKey: key,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(disableAnimations: reduce),
                child: child!,
              ),
              home: const Scaffold(body: Text('首页')),
            ),
          );
          key.currentState!.push(
            MaterialPageRoute(builder: (_) => const Scaffold(key: detail)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 90));
          expect(
            tester.getTopLeft(find.byKey(detail)).dx,
            reduce ? equals(0) : greaterThan(0),
          );
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(find.byKey(detail)), Offset.zero);
          if (platform == TargetPlatform.iOS) {
            await tester.dragFrom(const Offset(2, 180), const Offset(640, 0));
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
          expect(find.byKey(detail), findsNothing);
          expect(find.text('首页'), findsOneWidget);
        },
      );
    }
  }
}
