import 'package:adk_dart/adk_core.dart';

/// A bounded ADK agent. Data stays in meeting-scoped closures. ADK sees
/// only progress events, never transcript/credential history that it could
/// implicitly replay on the next call.
final class _MeetingAgent extends BaseAgent {
  _MeetingAgent(String name, this.step) : super(name: name);

  final Future<void> Function() step;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    await step();
    yield Event(
      author: name,
      invocationId: context.invocationId,
      state: {name: true},
    );
  }
}

Future<void> runWorkflow({
  required Future<void> Function() proofread,
  required Future<void> Function() decisions,
  required Future<void> Function() actions,
  required Future<void> Function() verify,
}) async {
  // Let the other parallel branch commit its milestone even after one
  // fails. Rethrow only at the join, before scheduling any further calls.
  Object? failure;
  Future<void> settle(Future<void> Function() branch) async {
    try {
      await branch();
    } catch (e) {
      failure ??= e;
    }
  }

  final runner = InMemoryRunner(
    agent: SequentialAgent(
      name: 'meeting',
      subAgents: [
        _MeetingAgent('proofread', proofread),
        ParallelAgent(
          name: 'extract',
          subAgents: [
            _MeetingAgent('decisions', () => settle(decisions)),
            _MeetingAgent('actions', () => settle(actions)),
          ],
        ),
        _MeetingAgent('verify', () async {
          if (failure != null) throw failure!;
          await verify();
        }),
      ],
    ),
  );
  try {
    final session = await runner.sessionService.createSession(
      appName: runner.appName,
      userId: 'local',
    );
    await runner
        .runAsync(
          userId: 'local',
          sessionId: session.id,
          newMessage: Content.userText('start'),
        )
        .drain<void>();
  } finally {
    await runner.close();
  }
}
