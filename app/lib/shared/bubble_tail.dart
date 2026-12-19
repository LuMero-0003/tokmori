import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Where a speech bubble's tail sits: on [side] of the bubble, its base
/// centred [at] along that side (x for top and bottom, y for left and
/// right, in the bubble's own coordinates).
typedef BubbleTail = ({AxisDirection side, double at});

/// The tail of a bubble at [bubble] pointing at [target]: on the side
/// facing it, at the point of that side nearest to it, but never into
/// the rounded corners ([radius] plus the tail's [halfWidth]); centred on
/// a side too short for that.
BubbleTail bubbleTail(
  Rect bubble,
  Offset target, {
  required double radius,
  required double halfWidth,
}) {
  final AxisDirection side;
  if (target.dy >= bubble.bottom) {
    side = AxisDirection.down;
  } else if (target.dy <= bubble.top) {
    side = AxisDirection.up;
  } else if (target.dx <= bubble.left) {
    side = AxisDirection.left;
  } else if (target.dx >= bubble.right) {
    side = AxisDirection.right;
  } else {
    // Inside (should not happen): the nearest side.
    final d = {
      AxisDirection.up: target.dy - bubble.top,
      AxisDirection.down: bubble.bottom - target.dy,
      AxisDirection.left: target.dx - bubble.left,
      AxisDirection.right: bubble.right - target.dx,
    };
    side = d.entries.reduce((a, b) => a.value <= b.value ? a : b).key;
  }
  final horizontal = side == AxisDirection.up || side == AxisDirection.down;
  final length = horizontal ? bubble.width : bubble.height;
  final want = horizontal ? target.dx - bubble.left : target.dy - bubble.top;
  final lo = radius + halfWidth;
  final hi = length - radius - halfWidth;
  final at = hi < lo ? length / 2 : want.clamp(lo, hi).toDouble();
  return (side: side, at: at);
}

/// The outline of a [size] bubble with corner [radius] and a tail [tail]
/// [length] long and [halfWidth] * 2 wide at its base, its tip leaning
/// toward [target] (local coordinates) by at most [halfWidth]: one closed
/// path, so fill and border have no seam.
Path bubblePath(
  Size size,
  BubbleTail tail, {
  required double radius,
  required double length,
  required double halfWidth,
  required Offset target,
}) {
  final body = Path()
    ..addRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
    );
  final a = tail.at;
  late final Offset b1, b2, tip;
  // The base sits a little inside the body, so the union has no gap.
  const overlap = 1.0;
  switch (tail.side) {
    case AxisDirection.down:
      final lean = (target.dx - a).clamp(-halfWidth, halfWidth);
      b1 = Offset(a - halfWidth, size.height - overlap);
      b2 = Offset(a + halfWidth, size.height - overlap);
      tip = Offset(a + lean, size.height + length);
    case AxisDirection.up:
      final lean = (target.dx - a).clamp(-halfWidth, halfWidth);
      b1 = Offset(a - halfWidth, overlap);
      b2 = Offset(a + halfWidth, overlap);
      tip = Offset(a + lean, -length);
    case AxisDirection.left:
      final lean = (target.dy - a).clamp(-halfWidth, halfWidth);
      b1 = Offset(overlap, a - halfWidth);
      b2 = Offset(overlap, a + halfWidth);
      tip = Offset(-length, a + lean);
    case AxisDirection.right:
      final lean = (target.dy - a).clamp(-halfWidth, halfWidth);
      b1 = Offset(size.width - overlap, a - halfWidth);
      b2 = Offset(size.width - overlap, a + halfWidth);
      tip = Offset(size.width + length, a + lean);
  }
  final t = Path()
    ..moveTo(b1.dx, b1.dy)
    ..lineTo(tip.dx, tip.dy)
    ..lineTo(b2.dx, b2.dy)
    ..close();
  return Path.combine(PathOperation.union, body, t);
}

/// A speech bubble around [child] whose tail points at [target] (global
/// coordinates, e.g. Mori's head): fill, a [borderColor] outline and a
/// soft shadow, drawn as one shape.
class TailedBubble extends SingleChildRenderObjectWidget {
  const TailedBubble({
    super.key,
    required this.target,
    required this.color,
    required this.borderColor,
    required this.shadowColor,
    this.radius = 12,
    super.child,
  });

  final Offset? target;
  final Color color;
  final Color borderColor;
  final Color shadowColor;
  final double radius;

  static const tailLength = 6.0;
  static const tailHalfWidth = 5.0;

  @override
  RenderTailedBubble createRenderObject(BuildContext context) =>
      RenderTailedBubble(
        target: target,
        color: color,
        borderColor: borderColor,
        shadowColor: shadowColor,
        radius: radius,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderTailedBubble renderObject,
  ) {
    renderObject
      ..target = target
      ..color = color
      ..borderColor = borderColor
      ..shadowColor = shadowColor
      ..radius = radius;
  }
}

class RenderTailedBubble extends RenderProxyBox {
  RenderTailedBubble({
    required this._target,
    required this._color,
    required this._borderColor,
    required this._shadowColor,
    required this._radius,
  });

  Offset? _target;
  set target(Offset? v) {
    if (v == _target) return;
    _target = v;
    markNeedsPaint();
  }

  Color _color;
  set color(Color v) {
    if (v == _color) return;
    _color = v;
    markNeedsPaint();
  }

  Color _borderColor;
  set borderColor(Color v) {
    if (v == _borderColor) return;
    _borderColor = v;
    markNeedsPaint();
  }

  Color _shadowColor;
  set shadowColor(Color v) {
    if (v == _shadowColor) return;
    _shadowColor = v;
    markNeedsPaint();
  }

  double _radius;
  set radius(double v) {
    if (v == _radius) return;
    _radius = v;
    markNeedsPaint();
  }

  /// The tail as last painted (for tests).
  BubbleTail? lastTail;

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas;
    final target = _target;
    Path path;
    if (target == null) {
      lastTail = null;
      path = Path()
        ..addRRect(
          RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(_radius)),
        );
    } else {
      final origin = localToGlobal(Offset.zero);
      final local = target - origin;
      final tail = bubbleTail(
        Offset.zero & size,
        local,
        radius: _radius,
        halfWidth: TailedBubble.tailHalfWidth,
      );
      lastTail = tail;
      path = bubblePath(
        size,
        tail,
        radius: _radius,
        length: TailedBubble.tailLength,
        halfWidth: TailedBubble.tailHalfWidth,
        target: local,
      );
    }
    path = path.shift(offset);
    canvas
      ..drawPath(path, BoxShadow(color: _shadowColor, blurRadius: 4).toPaint())
      ..drawPath(path, Paint()..color = _color)
      ..drawPath(
        path,
        Paint()
          ..color = _borderColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..isAntiAlias = true,
      );
    super.paint(context, offset);
  }

  @override
  Rect get paintBounds =>
      (Offset.zero & size).inflate(TailedBubble.tailLength + 4);
}
