import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/ai/workflow.dart';

void main() {
  test(
    'verify follows proof and both parallel extraction checkpoints',
    () async {
      final started = Completer<void>();
      final events = <String>[];
      await runWorkflow(
        proofread: () async => events.add('proof'),
        decisions: () async {
          await started.future;
          events.add('decision');
        },
        actions: () async {
          events.add('action');
          started.complete();
        },
        verify: () async => events.add('verify'),
      );
      expect(events, ['proof', 'action', 'decision', 'verify']);
    },
  );

  test(
    'save sibling checkpoint after a branch fails and skip verification',
    () async {
      final events = <String>[];
      final failed = Completer<void>();
      await expectLater(
        runWorkflow(
          proofread: () async {},
          decisions: () async {
            failed.complete();
            throw StateError('mock failure');
          },
          actions: () async {
            await failed.future;
            await Future<void>.delayed(Duration.zero);
            events.add('action');
          },
          verify: () async => events.add('verify'),
        ),
        throwsStateError,
      );
      expect(events, ['action']);
    },
  );
}
