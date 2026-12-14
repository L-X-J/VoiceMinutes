import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models.dart';

enum WorkspaceView {
  settings('设置', 980, .90),
  export('导出与分享', 1140, .92),
  revision('AI 对话修订', 1280, .94);

  const WorkspaceView(this.title, this.maxWidth, this.widthFraction);
  final String title;
  final double maxWidth, widthFraction;
}

/// The browser delegate owns the history entry. Only a local meeting ID,
/// document mode and view name are used to reconstruct a window on Forward.
abstract interface class WorkspaceWindowDelegate {
  Future<void> openWindow(WindowRequest request);
}

class WindowRequest {
  WindowRequest(
    this.view, {
    required this.child,
    this.meeting,
    this.mode = MinuteMode.structured,
    this.initialMinutes = false,
  });

  final WorkspaceView view;
  final Widget child;
  final Meeting? meeting;
  final MinuteMode mode;
  final bool initialMinutes;
  final closed = Completer<void>();
  _DesktopWindowState? _frame;

  bool get isCurrent => _frame?._isCurrent == true;
  Future<bool> canLeave() async => await _frame?._canLeave() ?? false;
}

// A root overlay context (for example, a completion snackbar action) has
// no current ModalRoute. Guard those activations on native navigators too.
final _openWindows = Expando<bool>();

Future<void> showWorkspaceWindow(
  BuildContext context,
  WorkspaceView view, {
  required Widget child,
  Meeting? meeting,
  MinuteMode mode = MinuteMode.structured,
  bool initialMinutes = false,
}) async {
  // Handles rapid double activation before the next frame draws the barrier.
  if (ModalRoute.of(context)?.isCurrent == false ||
      context.findAncestorWidgetOfExactType<DesktopWindow>() != null) {
    return;
  }
  final Object? delegate = Router.maybeOf(context)?.routerDelegate;
  if (delegate is WorkspaceWindowDelegate) {
    await delegate.openWindow(
      WindowRequest(
        view,
        child: child,
        meeting: meeting,
        mode: mode,
        initialMinutes: initialMinutes,
      ),
    );
  } else {
    final navigator = Navigator.of(context);
    if (_openWindows[navigator] == true) return;
    _openWindows[navigator] = true;
    try {
      await navigator.push(_windowRoute(context, child));
    } finally {
      _openWindows[navigator] = null;
    }
  }
}

class WorkspaceWindowPage extends Page<void> {
  WorkspaceWindowPage(this.request, this.onClose)
    : super(key: ObjectKey(request));

  final WindowRequest request;
  final VoidCallback onClose;

  @override
  Route<void> createRoute(BuildContext context) =>
      _windowRoute(context, request.child, settings: this);
}

Route<void> _windowRoute(
  BuildContext context,
  Widget child, {
  RouteSettings? settings,
}) => RawDialogRoute<void>(
  settings: settings,
  barrierColor: Colors.black.withValues(alpha: .38),
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  transitionDuration: const Duration(milliseconds: 175),
  traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  requestFocus: true,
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

/// Keep the same route and feature state when a desktop window becomes a
/// full-screen phone view. Feature widgets own their controllers and drafts.
class DesktopWindow extends StatefulWidget {
  const DesktopWindow({
    super.key,
    required this.view,
    required this.child,
    this.canLeave,
    this.handleBack,
  });

  final WorkspaceView view;
  final Widget child;
  final Future<bool> Function()? canLeave;

  /// A nested settings route or the phone export preview may take Back first.
  final Future<bool> Function()? handleBack;

  static Size _available(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final insets = MediaQuery.viewInsetsOf(context);
    return insets.deflateSize(safe.deflateSize(MediaQuery.sizeOf(context)));
  }

  static bool isWide(BuildContext context) {
    final size = _available(context);
    return size.width >= 900 && size.height >= 480;
  }

  @override
  State<DesktopWindow> createState() => _DesktopWindowState();
}

class _DesktopWindowState extends State<DesktopWindow> {
  bool _checking = false, _closing = false;
  ModalRoute<dynamic>? _route;
  WindowRequest? _request;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (_route?.settings case WorkspaceWindowPage page) {
      _request = page.request;
      _request!._frame = this;
    }
  }

  @override
  void dispose() {
    _request?._frame = null;
    super.dispose();
  }

  bool get _isCurrent => mounted && _route?.isCurrent == true;

  Future<bool> _canLeave() async {
    if (_checking || _closing || !_isCurrent) return false;
    _checking = true;
    try {
      final allowed = await widget.canLeave?.call() ?? true;
      return allowed && _isCurrent;
    } finally {
      _checking = false;
    }
  }

  Future<void> _close() async {
    if (!await _canLeave() || !mounted || _closing || !_isCurrent) return;
    _closing = true;
    if (_route?.settings case WorkspaceWindowPage page) {
      page.onClose();
    } else {
      Navigator.pop(context);
    }
  }

  Future<void> _back() async {
    if (_closing || _checking || !_isCurrent) return;
    if (await widget.handleBack?.call() == true || !mounted) return;
    await _close();
  }

  Widget _panel(BuildContext context) {
    final size = DesktopWindow._available(context);
    final theme = Theme.of(context);
    final view = widget.view;
    final panel = SizedBox(
      width: (size.width * view.widthFraction).clamp(0, view.maxWidth),
      height: (size.height * .9).clamp(
        0,
        view == WorkspaceView.settings ? 800 : 960,
      ),
      child: Material(
        key: ValueKey('${view.name}-window'),
        color: theme.colorScheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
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
                      view.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭${view.title}',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: _close,
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(child: widget.child),
          ],
        ),
      ),
    );
    // Center inside the visible area. The nested Scaffold must not subtract
    // keyboard space again when editing on landscape tablets.
    return Padding(
      padding: MediaQuery.viewInsetsOf(context),
      child: MediaQuery.removeViewInsets(
        context: context,
        removeTop: true,
        removeBottom: true,
        removeLeft: true,
        removeRight: true,
        child: SafeArea(child: Center(child: panel)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _back();
    },
    child: CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: ScaffoldMessenger(
          child: DesktopWindow.isWide(context) ? _panel(context) : widget.child,
        ),
      ),
    ),
  );
}
