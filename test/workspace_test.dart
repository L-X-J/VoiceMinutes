import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/detail.dart';
import 'package:voiceminutes/main.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/vault.dart';

class _Memory extends Fake implements Vault {
  @override
  Future<void> replace(Map<String, String> records) async {}
}

void main() {
  testWidgets(
    'desktop shares transcript, evidence, library actions and compact controls',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1366, 840);
      addTearDown(tester.view.reset);
      final meeting =
          Meeting(id: 'weekly', title: '研发周会', dir: 'local', ms: 60000)
            ..status = 'ready'
            ..segments = [
              Segment(
                id: 's1',
                start: 0,
                end: 30000,
                speaker: 'S1',
                text: '产品设计讨论',
              ),
              Segment(
                id: 's2',
                start: 30000,
                end: 50000,
                speaker: 'S2',
                text: '确认上线',
              ),
            ]
            ..minutes = {
              'summary': '总结',
              'decisions': [
                {
                  'text': '确认交付日期',
                  'evidenceSegmentIds': ['s2'],
                },
              ],
            };
      store.db = _Memory();
      store.meetings
        ..clear()
        ..add(meeting);
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(audio, (
        call,
      ) async {
        calls.add(call);
        if (call.method == 'position') return {'playing': false, 'ms': 30000};
        return null;
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(Brightness.light),
          home: const LibraryPage(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('会议逐字稿'), findsOneWidget);
      expect(find.text('AI 会议纪要'), findsOneWidget);
      expect(find.text('产品设计讨论'), findsOneWidget);
      expect(find.text('总结'), findsOneWidget);
      final grip = find.bySemanticsLabel('调整会议库宽度');
      final before = tester.getCenter(grip).dx;
      await tester.drag(grip, const Offset(70, 0));
      await tester.pumpAndSettle();
      expect(tester.getCenter(grip).dx, greaterThan(before));
      await tester.tap(find.text('00:30').last);
      await tester.pumpAndSettle();
      expect(
        calls.where((c) => c.method == 'play').last.arguments['ms'],
        30000,
      );
      final detail = tester.state(find.byType(DetailPage));
      final firstExport = calls.length;
      await tester.tap(find.byTooltip('导出与分享'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('export-window')), findsOneWidget);
      expect(find.text('会议记录'), findsOneWidget);
      expect(tester.state(find.byType(DetailPage)), same(detail));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(DetailPage)), same(detail));
      expect(tester.getCenter(grip).dx, greaterThan(before));
      expect(
        calls
            .skip(firstExport)
            .where(
              (c) => c.method == 'stopPlayer' || c.method == 'pausePlayer',
            ),
        isEmpty,
      );
      await tester.tap(find.byTooltip('收起会议库'));
      await tester.pumpAndSettle();
      expect(find.text('会议记录'), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('会议记录'), findsOneWidget);
      await tester.tap(
        find.text('研发周会').first,
        kind: PointerDeviceKind.mouse,
        buttons: 2,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('收藏'));
      await tester.pumpAndSettle();
      expect(meeting.favorite, isTrue);
      await tester.tap(find.text('笔记'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '下周再议');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(meeting.notes, '下周再议');
      tester.view.physicalSize = const Size(820, 690);
      await tester.pumpAndSettle();
      expect(find.text('会议记录'), findsOneWidget);
      expect(find.text('逐字稿'), findsOneWidget);
      tester.view.physicalSize = const Size(375, 730);
      await tester.pumpAndSettle();
      expect(find.text('最近会议'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}
