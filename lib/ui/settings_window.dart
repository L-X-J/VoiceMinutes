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

Future<void> showMinuteSettings(BuildContext context) => showWorkspaceWindow(
  context,
  WorkspaceView.settings,
  initialMinutes: true,
  child: const SettingsPage(initialMinutes: true),
);

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.initialMinutes = false});
  final bool initialMinutes;

  @override
  State<SettingsPage> createState() => SettingsPageState();
}

class SettingsPageState extends State<SettingsPage> {
  final _navigator = GlobalKey<NavigatorState>();
  final _forms = <SettingsGuardState>{};
  final _appInfo = installedAppInfo();
  late _Category _category = widget.initialMinutes
      ? _Category.minutes
      : _Category.general;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _registerLicenses();
  }

  Future<bool> canLeave() async {
    if (_checking) return false;
    _checking = true;
    try {
      return await SettingsDrafts.allowLeaving(context, _forms);
    } finally {
      _checking = false;
    }
  }

  void _close() => Navigator.maybePop(context);

  Future<void> _select(_Category next) async {
    if (next == _category || !await canLeave() || !mounted) return;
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
    final wide = DesktopWindow.isWide(context);
    final content = _content(wide);
    return DesktopWindow(
      view: WorkspaceView.settings,
      canLeave: canLeave,
      handleBack: () => _navigator.currentState!.maybePop(),
      child: wide
          ? Row(
              children: [
                _rail(context),
                const VerticalDivider(width: 1),
                // Isolate the inner modal barrier so it cannot hide the rail or
                // close button from keyboard and screen reader users.
                Expanded(
                  child: Semantics(
                    container: true,
                    explicitChildNodes: true,
                    child: content,
                  ),
                ),
              ],
            )
          : content,
    );
  }
}
