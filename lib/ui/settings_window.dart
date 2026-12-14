part of '../settings.dart';

enum _Category {
  general('常规设置', Icons.tune_rounded),
  recording('录音与存储', Icons.mic_none_rounded),
  key('阿里云百炼', Icons.key_rounded),
  models('模型与费用', Icons.auto_awesome_outlined),
  minutes('纪要设置', Icons.article_outlined),
  backup('数据与备份', Icons.backup_outlined),
  about('关于声笺', Icons.info_outline_rounded);

  const _Category(this.label, this.icon);
  final String label;
  final IconData icon;
}

// Keep one route and one nested navigator across window resizes. In particular,
// do not pop the current meeting or replace a form while the user is typing.
class SettingsWindow extends Page<void> {
  const SettingsWindow({super.key, required this.child});
  final SettingsPage child;

  @override
  Route<void> createRoute(BuildContext context) =>
      settingsRoute(context, settings: this, child: child);
}

Route<void> settingsRoute(
  BuildContext context, {
  RouteSettings? settings,
  SettingsPage child = const SettingsPage(),
}) => RawDialogRoute<void>(
  settings: settings,
  barrierColor: Colors.black.withValues(alpha: .38),
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  transitionDuration: const Duration(milliseconds: 175),
  traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  pageBuilder: (_, _, _) => child,
  transitionBuilder: (context, animation, _, child) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final curve = animation.drive(CurveTween(curve: Curves.easeOutCubic));
    return FadeTransition(
      opacity: curve,
      child: ScaleTransition(
        scale: curve.drive(Tween(begin: .982, end: 1.0)),
        child: child,
      ),
    );
  },
);

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.onClose});
  final VoidCallback? onClose;

  @override
  State<SettingsPage> createState() => SettingsPageState();
}

class SettingsPageState extends State<SettingsPage> {
  final _navigator = GlobalKey<NavigatorState>();
  final _forms = <SettingsGuardState>{};
  final _appInfo = installedAppInfo();
  _Category _category = _Category.general;
  bool _checking = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _registerLicenses();
  }

  bool get isCurrent => ModalRoute.of(context)?.isCurrent == true;

  Future<bool> canLeave() async {
    if (_checking) return false;
    _checking = true;
    try {
      return await SettingsDrafts.allowLeaving(context, _forms);
    } finally {
      _checking = false;
    }
  }

  Future<void> _close() async {
    // Repeated Esc during the transition must never pop the route underneath.
    if (_closing || !isCurrent || !await canLeave() || !mounted || !isCurrent) {
      return;
    }
    _closing = true;
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> _back() async {
    if (_closing || !isCurrent) return;
    if (await _navigator.currentState!.maybePop() || !mounted) return;
    await _close();
  }

  Future<void> _select(_Category next) async {
    if (_closing || next == _category || !await canLeave() || !mounted) return;
    setState(() => _category = next);
  }

  Widget _rail(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      width: 202,
      child: ListView(
        primary: false,
        padding: const EdgeInsets.all(12),
        children: [
          for (final section in _Category.values)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: ListTile(
                selected: section == _category,
                selectedTileColor: colors.primary.withValues(alpha: .10),
                leading: Icon(section.icon, size: 20),
                minLeadingWidth: 22,
                horizontalTitleGap: 10,
                minTileHeight: 46,
                title: Text(
                  section.label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: section == _category
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                onTap: () => _select(section),
              ),
            ),
        ],
      ),
    );
  }

  Widget _content(bool wide) => SettingsDrafts(
    forms: _forms,
    child: Navigator(
      key: _navigator,
      pages: [
        MaterialPage<void>(
          key: const ValueKey(_Category.general),
          child: _Overview(
            category: wide ? _Category.general : null,
            info: _appInfo,
            select: _select,
            close: _close,
          ),
        ),
        if (_category != _Category.general)
          MaterialPage<void>(
            key: ValueKey(_category),
            child: switch (_category) {
              _Category.key => const KeyPage(),
              _Category.models => const ModelSettingsPage(),
              _Category.minutes => const _MinuteSettings(),
              _ => _Overview(
                category: _category,
                info: _appInfo,
                select: _select,
                close: _close,
              ),
            },
          ),
      ],
      onDidRemovePage: (page) {
        if (mounted && page.key == ValueKey(_category)) {
          setState(() => _category = _Category.general);
        }
      },
      onGenerateRoute: (settings) => settings.name == '/key'
          ? MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => const KeyPage(),
            )
          : null,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 900 && size.height >= 480;
    final colors = Theme.of(context).colorScheme;
    final content = _content(wide);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
        child: ScaffoldMessenger(
          child: wide
              ? Center(
                  child: SizedBox(
                    width: (size.width * .9).clamp(0, 980),
                    height: (size.height * .88).clamp(0, 800),
                    child: Material(
                      key: const ValueKey('settings-window'),
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(22),
                      clipBehavior: Clip.antiAlias,
                      elevation: 12,
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(24, 8, 12, 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '设置',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge
                                        ?.copyWith(fontWeight: FontWeight.bold),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '关闭设置',
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: _close,
                                ),
                              ],
                            ),
                          ),
                          const Divider(height: 1),
                          Expanded(
                            child: Row(
                              children: [
                                _rail(context),
                                const VerticalDivider(width: 1),
                                // Each nested route installs a modal barrier. Isolate
                                // its semantics so the rail and close button stay
                                // available to screen readers and keyboard users.
                                Expanded(
                                  child: Semantics(
                                    container: true,
                                    explicitChildNodes: true,
                                    child: content,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : content,
        ),
      ),
    );
  }
}
