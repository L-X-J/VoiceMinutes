import 'package:material_ui/material_ui.dart';

/// Keep the platform back gestures, including iOS's interactive edge swipe.
final PageTransitionsTheme appPageTransitions = _AppPageTransitions();

class _AndroidMotion extends PredictiveBackPageTransitionsBuilder {
  const _AndroidMotion();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 340);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 280);
}

class _AppPageTransitions extends PageTransitionsTheme {
  _AppPageTransitions()
    : super(
        builders: {
          ...const PageTransitionsTheme().builders,
          TargetPlatform.android: const _AndroidMotion(),
        },
      );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // Still install the platform's gesture recognizers with reduced motion.
    final reduce = MediaQuery.disableAnimationsOf(context);
    return super.buildTransitions(
      route,
      context,
      reduce ? kAlwaysCompleteAnimation : animation,
      reduce ? kAlwaysDismissedAnimation : secondaryAnimation,
      child,
    );
  }
}

/// An in-place page change. Give sibling views of the same type distinct keys.
/// Changes to a page's data, search query, or scroll position stay in place.
class PageSwitch extends StatelessWidget {
  const PageSwitch({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: ClipRect(
        child: AnimatedSwitcher(
          duration: reduce ? Duration.zero : const Duration(milliseconds: 300),
          reverseDuration: reduce
              ? Duration.zero
              : const Duration(milliseconds: 170),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: _transition,
          layoutBuilder: (current, previous) =>
              _layout(current, reduce ? const [] : previous),
          child: child,
        ),
      ),
    );
  }

  static Widget _transition(Widget child, Animation<double> animation) =>
      FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, .045),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      );

  // Never let a fading page receive taps or keyboard/screen reader focus.
  static Widget _layout(Widget? current, List<Widget> previous) => Stack(
    fit: StackFit.expand,
    children: [
      for (final page in [...previous, ?current])
        IgnorePointer(
          key: page.key,
          ignoring: page != current,
          child: ExcludeSemantics(
            excluding: page != current,
            child: ExcludeFocus(excluding: page != current, child: page),
          ),
        ),
    ],
  );
}
