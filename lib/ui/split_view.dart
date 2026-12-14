import 'package:material_ui/material_ui.dart';

/// A divider that preserves the preferred size across window changes, without
/// shrinking either pane below its usable width. Double click to reset.
class SplitView extends StatefulWidget {
  const SplitView({
    required this.left,
    required this.right,
    required this.label,
    required this.minLeft,
    required this.minRight,
    this.initialLeft,
    this.maxLeft = double.infinity,
    super.key,
  });

  final Widget left, right;
  final String label;
  final double minLeft, minRight, maxLeft;
  final double? initialLeft;

  @override
  State<SplitView> createState() => _SplitViewState();
}

class _SplitViewState extends State<SplitView> {
  double? _width;
  bool _highlight = false;
  static const _grip = 9.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final cs = Theme.of(context).colorScheme;
      final available = box.maxWidth - _grip;
      final end = (available - widget.minRight).clamp(0.0, widget.maxLeft);
      final start = widget.minLeft.clamp(0.0, end);
      final width = (_width ?? widget.initialLeft ?? available / 2).clamp(
        start,
        end,
      );
      void resize(double delta) =>
          setState(() => _width = (width + delta).clamp(start, end));
      return Row(
        children: [
          SizedBox(width: width, child: widget.left),
          Semantics(
            container: true,
            label: widget.label,
            onIncrease: () => resize(32),
            onDecrease: () => resize(-32),
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              onEnter: (_) => setState(() => _highlight = true),
              onExit: (_) => setState(() => _highlight = false),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: () => setState(() => _width = null),
                onHorizontalDragUpdate: (e) => resize(e.delta.dx),
                child: SizedBox(
                  width: _grip,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      VerticalDivider(
                        width: 1,
                        thickness: 1,
                        color: cs.outlineVariant,
                      ),
                      Container(
                        width: 3,
                        height: 32,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          color: _highlight ? cs.primary : cs.outlineVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Expanded(child: widget.right),
        ],
      );
    },
  );
}
