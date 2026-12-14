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
  GlobalKey<SettingsPageState>? _settingsKey;
  bool get _settings => _settingsKey != null;

  void select(String? id, {bool settings = false}) {
    selected = id;
    if (settings) {
      _settingsKey ??= GlobalKey<SettingsPageState>();
    } else {
      _settingsKey = null;
    }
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
    final nav = navigatorKey.currentState;
    final window = _settingsKey?.currentState;
    // A browser pop is a route replacement, so Navigator's PopScope would
    // otherwise be bypassed. Never discard a form or a dialog under it.
    if (window != null && (!settings || selected != next)) {
      if (!window.isCurrent) {
        await nav?.maybePop();
        return;
      }
      if (!await window.canLeave()) return;
    } else if (window == null &&
        nav != null &&
        nav.canPop() &&
        (selected != next || settings)) {
      if (await nav.maybePop()) return;
    }
    select(next, settings: settings);
  }

  @override
  Widget build(BuildContext context) => Navigator(
    key: navigatorKey,
    pages: [
      const MaterialPage<void>(key: ValueKey('library'), child: _EntryPage()),
      if (_settingsKey case final key?)
        SettingsWindow(
          key: ValueKey(key),
          child: SettingsPage(
            key: key,
            onClose: () => Router.neglect(context, () => select(selected)),
          ),
        ),
    ],
    onDidRemovePage: (page) {
      if (_settings && page.key == ValueKey(_settingsKey!)) select(selected);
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
