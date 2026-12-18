import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'theme.dart';

/// One entry of [showTokMenu].
class TokMenuItem<T> {
  const TokMenuItem({required this.value, required this.label, this.icon});

  final T value;
  final String label;
  final Widget? icon;
}

/// A context menu in the app's style, the Flutter twin of the native widget
/// menu (`windows/runner/popup_menu.cpp`): a rounded card with a thin edge
/// and shadow, 34 px rows with an icon column, the accent as hover. It
/// fades in and out over [Motion.fast] (at once under reduced motion),
/// opens at [position] (global) and turns away from the window's edges.
/// Escape or a click outside closes it with null.
Future<T?> showTokMenu<T>({
  required BuildContext context,
  required Offset position,
  required List<TokMenuItem<T>> items,
}) => Navigator.of(context).push(
  _TokMenuRoute<T>(
    position: position,
    items: items,
    duration: Motion.of(context, Motion.fast),
  ),
);

class _TokMenuRoute<T> extends PopupRoute<T> {
  _TokMenuRoute({
    required this.position,
    required this.items,
    required this.duration,
  });

  final Offset position;
  final List<TokMenuItem<T>> items;
  final Duration duration;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '메뉴 닫기';

  @override
  Duration get transitionDuration => duration;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(
    opacity: CurvedAnimation(
      parent: animation,
      curve: Motion.enter,
      reverseCurve: Motion.exit,
    ),
    child: child,
  );

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final overlay = Navigator.of(context).overlay!.context.findRenderObject();
    final local = overlay is RenderBox
        ? overlay.globalToLocal(position)
        : position;
    return CustomSingleChildLayout(
      delegate: _MenuLayout(local),
      child: TokMenu<T>(
        items: items,
        onSelected: (v) => Navigator.of(context).pop(v),
      ),
    );
  }
}

/// Puts the menu's top-left corner at the click, or its right or bottom
/// edge there when it would leave the window; never closer than 8 px to an
/// edge.
class _MenuLayout extends SingleChildLayoutDelegate {
  const _MenuLayout(this.at);
  final Offset at;
  static const _margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest)
          .deflate(const EdgeInsets.all(_margin));

  @override
  Offset getPositionForChild(Size size, Size child) {
    var x = at.dx;
    var y = at.dy;
    if (x + child.width > size.width - _margin) x -= child.width;
    if (y + child.height > size.height - _margin) y -= child.height;
    return Offset(
      x.clamp(_margin, size.width - _margin - child.width),
      y.clamp(_margin, size.height - _margin - child.height),
    );
  }

  @override
  bool shouldRelayout(_MenuLayout old) => old.at != at;
}

/// The menu card itself (see [showTokMenu]).
class TokMenu<T> extends StatelessWidget {
  const TokMenu({super.key, required this.items, required this.onSelected});

  final List<TokMenuItem<T>> items;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final palette = TokPalette.of(context);
    // Material: the text styles of the app (a route has no Material of its
    // own). The menu takes the keyboard focus without lighting an item;
    // Tab or the arrows move into the items, Escape closes it.
    return Material(
      type: MaterialType.transparency,
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        child: FocusScope(
          autofocus: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 190),
            child: DecoratedBox(
              decoration: menuDecoration(palette, dark: dark),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: IntrinsicWidth(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final item in items)
                        _TokMenuTile(
                          item: item,
                          dark: dark,
                          onTap: () => onSelected(item.value),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TokMenuTile<T> extends StatefulWidget {
  const _TokMenuTile({
    required this.item,
    required this.dark,
    required this.onTap,
  });

  final TokMenuItem<T> item;
  final bool dark;
  final VoidCallback onTap;

  @override
  State<_TokMenuTile<T>> createState() => _TokMenuTileState<T>();
}

class _TokMenuTileState<T> extends State<_TokMenuTile<T>> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final lit = _hover || _focus;
    return Semantics(
      button: true,
      label: widget.item.label,
      excludeSemantics: true,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: Motion.of(context, Motion.tap),
            height: 34,
            decoration: BoxDecoration(
              color: lit
                  ? TokColors.accent.withValues(
                      alpha: widget.dark ? 0.22 : 0.16,
                    )
                  : TokColors.accent.withValues(alpha: 0),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 34,
                  child: Center(
                    child: IconTheme.merge(
                      data: IconThemeData(size: 16, color: palette.text),
                      child: widget.item.icon ?? const SizedBox.shrink(),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 14),
                  child: Text(
                    widget.item.label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 18 / 13.5,
                      fontWeight: FontWeight.w700,
                      color: palette.text,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
