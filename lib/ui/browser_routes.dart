part of '../main.dart';

// Only opaque local IDs appear in the URL. Opening a bookmark in another
// browser is harmless and falls back to the local library.
final _routes = _BrowserRoutes();

class _LocationParser extends RouteInformationParser<Uri> {
  const _LocationParser();

  @override
  Future<Uri> parseRouteInformation(RouteInformation routeInformation) async =>
      routeInformation.uri;

  @override
  RouteInformation restoreRouteInformation(Uri configuration) =>
      RouteInformation(uri: configuration);
}

class _BrowserRoutes extends RouterDelegate<Uri>
    with ChangeNotifier, PopNavigatorRouterDelegateMixin<Uri>
    implements WorkspaceWindowDelegate {
  @override
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  String? selected;
  WindowRequest? _window;

  void dismissMissingSelection() {
    if (selected != null && !store.meetings.any((m) => m.id == selected)) {
      selected = null;
      notifyListeners();
    }
  }

  void select(String? id, {WindowRequest? window}) {
    selected = id;
    if (_window != window) {
      _window?.closed.complete();
      _window = window;
    }
    notifyListeners();
  }

  @override
  Future<void> openWindow(WindowRequest request) async {
    if (_window != null || navigatorKey.currentState?.canPop() == true) return;
    select(request.meeting?.id ?? selected, window: request);
    await request.closed.future;
  }

  @override
  Uri get currentConfiguration => Uri(
    path: selected == null ? '/' : '/meeting/$selected',
    queryParameters: _window == null
        ? null
        : {
            'view': _window!.view.name,
            if (_window!.mode == MinuteMode.markdown) 'mode': 'markdown',
            if (_window!.initialMinutes) 'section': 'minutes',
          },
  );

  WindowRequest? _restoreWindow(Uri uri, Meeting? meeting) {
    // A bookmarked window may be opened in a fresh browser profile.
    if (!store.onboarded) return null;
    final query = uri.queryParameters;
    if (query['view'] == WorkspaceView.settings.name) {
      final minutes = query['section'] == 'minutes';
      return WindowRequest(
        WorkspaceView.settings,
        initialMinutes: minutes,
        child: SettingsPage(initialMinutes: minutes),
      );
    }
    if (meeting == null ||
        meeting.status == 'recording' ||
        meeting.pendingReview) {
      return null;
    }
    final mode = MinuteMode.parse(query['mode']);
    if (query['view'] == WorkspaceView.export.name) {
      return WindowRequest(
        WorkspaceView.export,
        meeting: meeting,
        mode: mode,
        child: ExportOptions(meeting, mode),
      );
    }
    if (query['view'] == WorkspaceView.revision.name &&
        store.canWriteMinutes &&
        !store.running &&
        !store.busy &&
        meeting.status != 'processing' &&
        meeting.hasMinutes(mode)) {
      return WindowRequest(
        WorkspaceView.revision,
        meeting: meeting,
        mode: mode,
        child: RevisionPage(meeting: meeting, mode: mode),
      );
    }
    return null;
  }

  @override
  Future<void> setNewRoutePath(Uri configuration) async {
    final path = configuration.pathSegments;
    final id = path.length == 2 && path.first == 'meeting' ? path.last : null;
    final meeting = store.meetings.where((m) => m.id == id).firstOrNull;
    final nav = navigatorKey.currentState;
    final window = _window;
    // A browser pop replaces pages, bypassing PopScope. Respect the top
    // dialog first, and guard drafts even when the target is another meeting.
    if (window != null) {
      if (configuration == currentConfiguration) return;
      if (!window.isCurrent) {
        await nav?.maybePop();
        return;
      }
      if (!await window.canLeave() || window != _window) return;
    } else if (nav != null && nav.canPop() && await nav.maybePop()) {
      return;
    }
    select(meeting?.id, window: _restoreWindow(configuration, meeting));
  }

  @override
  Widget build(BuildContext context) => Navigator(
    key: navigatorKey,
    pages: [
      const MaterialPage<void>(key: ValueKey('library'), child: _EntryPage()),
      if (_window case final request?)
        WorkspaceWindowPage(request, () {
          if (_window == request) {
            Router.neglect(context, () => select(selected));
          }
        }),
    ],
    onDidRemovePage: (page) {
      if (page is WorkspaceWindowPage && _window == page.request) {
        Router.neglect(context, () => select(selected));
      }
    },
    onGenerateRoute: (settings) => switch (settings.name) {
      '/key' => MaterialPageRoute<void>(
        settings: settings,
        builder: (_) => const KeyPage(),
      ),
      _ => null,
    },
  );
}
