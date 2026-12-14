import 'package:material_ui/material_ui.dart';

import '../store.dart';

/// Browser history and the category rail can remove multiple routes at once.
/// Include drafts on underlying pages too (for example when choosing a model).
class SettingsDrafts extends InheritedWidget {
  const SettingsDrafts({super.key, required this.forms, required super.child});

  final Set<SettingsGuardState> forms;

  static Future<bool> allowLeaving(
    BuildContext context,
    Iterable<SettingsGuardState> forms,
  ) async {
    final active = forms.where((form) => form.active);
    if (active.any((form) => form.saving)) return false;
    if (!active.any((form) => form.changed)) return true;
    return confirm(
      context,
      '放弃未保存的修改？',
      '返回编辑可以继续修改并保存。离开后，本次未保存的内容将丢失。',
      '放弃修改',
    );
  }

  @override
  bool updateShouldNotify(SettingsDrafts oldWidget) => forms != oldWidget.forms;
}

class SettingsGuard extends StatefulWidget {
  const SettingsGuard({
    super.key,
    required this.changed,
    this.saving = false,
    required this.child,
  });

  final bool changed, saving;
  final Widget child;

  @override
  State<SettingsGuard> createState() => SettingsGuardState();
}

class SettingsGuardState extends State<SettingsGuard> {
  Set<SettingsGuardState>? _forms;
  ModalRoute<dynamic>? _route;
  bool get saving => widget.saving;
  bool get changed => widget.changed;
  bool get active => _route?.isActive == true;
  bool _confirming = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _forms?.remove(this);
    _forms = context
        .dependOnInheritedWidgetOfExactType<SettingsDrafts>()
        ?.forms;
    _forms?.add(this);
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _forms?.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !widget.changed && !widget.saving,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop || _confirming) return;
      _confirming = true;
      final leave = await SettingsDrafts.allowLeaving(context, [this]);
      _confirming = false;
      if (leave && context.mounted && _route?.isCurrent == true) {
        Navigator.pop(context);
      }
    },
    child: widget.child,
  );
}
