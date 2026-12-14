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
    with ChangeNotifier, PopNavigatorRouterDelegateMixin<Uri> {
  @override
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  String? selected;
  bool _settings = false;

  void select(String? id, {bool settings = false}) {
    selected = id;
    _settings = settings;
    notifyListeners();
  }

  @override
  Uri get currentConfiguration => Uri(
    path: selected == null ? '/' : '/meeting/$selected',
    queryParameters: _settings ? {'view': 'settings'} : null,
  );

  @override
  Future<void> setNewRoutePath(Uri configuration) async {
    final path = configuration.pathSegments;
    final id = path.length == 2 && path.first == 'meeting' ? path.last : null;
    final next = store.meetings.any((m) => m.id == id) ? id : null;
    final settings = configuration.queryParameters['view'] == 'settings';
    // Dialogs and editors are local to the currently open meeting.
    final nav = navigatorKey.currentState;
    if (nav != null && selected != next) nav.popUntil((route) => route.isFirst);
    select(next, settings: settings);
  }

  @override
  Widget build(BuildContext context) => Navigator(
    key: navigatorKey,
    pages: [
      const MaterialPage<void>(key: ValueKey('library'), child: _EntryPage()),
      if (_settings)
        const MaterialPage<void>(
          key: ValueKey('settings'),
          child: SettingsPage(),
        ),
    ],
    onDidRemovePage: (page) {
      if (_settings && page.key == const ValueKey('settings')) select(selected);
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
