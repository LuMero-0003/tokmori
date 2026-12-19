import 'package:material_ui/material_ui.dart';

/// What a chart shows at a pointer position: the area it is about (in the
/// chart's own coordinates) and the text for it.
typedef ChartHit = ({Rect anchor, String text});

/// Shows the app's tooltip for the part of [child] under the mouse.
///
/// [hitTest] maps a pointer position to a [ChartHit] from the chart's
/// geometry alone. Only a change of hit rebuilds anything, and then only
/// the tip: [child] (the painters) is neither rebuilt nor repainted while
/// the mouse moves. The tip goes away when the pointer leaves, the page
/// scrolls or [data] changes (a refresh, another period).
class ChartTip extends StatefulWidget {
  const ChartTip({
    super.key,
    required this.hitTest,
    required this.child,
    this.data,
  });

  final ChartHit? Function(Size size, Offset local) hitTest;
  final Widget child;

  /// What the chart shows; a different value hides the tip.
  final Object? data;

  @override
  State<ChartTip> createState() => _ChartTipState();
}

class _ChartTipState extends State<ChartTip> {
  final _portal = OverlayPortalController();
  ChartHit? _hit;
  ScrollPosition? _scroll;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_hide);
      _scroll = scroll?..addListener(_hide);
    }
  }

  @override
  void didUpdateWidget(ChartTip old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data && _hit != null) {
      _hit = null;
      _portal.hide();
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_hide);
    super.dispose();
  }

  void _hide() {
    if (_hit != null) _update(null);
  }

  void _update(Offset? at) {
    final box = context.findRenderObject() as RenderBox?;
    final hit = at == null || box == null || !box.hasSize
        ? null
        : widget.hitTest(box.size, at);
    if (hit?.text == _hit?.text && hit?.anchor == _hit?.anchor) return;
    setState(() => _hit = hit);
    if (hit == null) {
      _portal.hide();
    } else {
      _portal.show();
    }
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: _portal,
    overlayChildBuilder: _tip,
    child: MouseRegion(
      onHover: (e) => _update(e.localPosition),
      onExit: (_) => _update(null),
      // Its own layer: nothing else repainting around it repaints the chart.
      child: RepaintBoundary(child: widget.child),
    ),
  );

  Widget _tip(BuildContext overlayContext) {
    final hit = _hit;
    final box = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (hit == null || box == null || overlay == null || !box.attached) {
      return const SizedBox.shrink();
    }
    final anchor = MatrixUtils.transformRect(
      box.getTransformTo(overlay),
      hit.anchor,
    );
    final theme = TooltipTheme.of(context);
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomSingleChildLayout(
          delegate: _TipLayout(anchor),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260),
            child: DecoratedBox(
              decoration: theme.decoration ?? const BoxDecoration(),
              child: Padding(
                padding: theme.padding ?? const EdgeInsets.all(8),
                child: Text(hit.text, style: theme.textStyle),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Above the anchor when there is room, else below; kept inside the
/// window.
class _TipLayout extends SingleChildLayoutDelegate {
  _TipLayout(this.anchor);
  final Rect anchor;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) => positionDependentBox(
    size: size,
    childSize: childSize,
    target: anchor.center,
    verticalOffset: anchor.height / 2 + 6,
    preferBelow: false,
    margin: 8,
  );

  @override
  bool shouldRelayout(_TipLayout old) => old.anchor != anchor;
}
