import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/main.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';

void main() {
  testWidgets(
    'home exposes capture before account setup and filters local meetings',
    (tester) async {
      tester.view.physicalSize = const Size(360, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      store.meetings.add(
        Meeting(id: '123', title: '研发周会', dir: 'private', ms: 73000)
          ..names = {'S1': '林工'},
      );
      await tester.pumpWidget(const ProviderScope(child: VoiceMinutes()));
      await tester.pumpAndSettle();
      expect(find.text('立即录音'), findsOneWidget);
      expect(find.text('上传录音'), findsOneWidget);
      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '林工');
      await tester.pumpAndSettle();
      expect(find.text('研发周会'), findsOneWidget);
      await tester.tap(find.text('收藏'));
      await tester.pumpAndSettle();
      expect(find.text('研发周会'), findsNothing);
      await tester.tap(find.byTooltip('首页'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('启用智能纪要'));
      await tester.pumpAndSettle();
      expect(find.textContaining('API Key'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
