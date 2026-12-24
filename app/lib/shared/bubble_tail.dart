import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// Where a speech bubble's tail sits: on [side] of the bubble, its base
/// [halfWidth] * 2 wide and centred [at] along that side (x for top and
/// bottom, y for left and right, in the bubble's own coordinates).
typedef BubbleTail = ({AxisDirection side, double at, double halfWidth});

/// The tail of a bubble at [bubble] pointing at [target], or null when the
/// bubble is too small for one.
///
/// The side: on [axis] when given (the way the bubble was placed: above
/// or below Mori, or beside it), toward the target; else the side the
/// line from the bubble's centre to the target leaves through. Along it,
/// the point nearest to the target, but never into the rounded corners
/// ([radius], as far as the size allows); the base narrows on a short
/// side.
BubbleTail? bubbleTail(
  Rect bubble,
  Offset target, {
  required double radius,
  required double halfWidth,
  Axis? axis,
}) {
  final c = bubble.center;
  final dx = target.dx - c.dx, dy = target.dy - c.dy;
  final horizontal =
      axis == Axis.horizontal ||
      (axis == null &&
          bubble.width > 0 &&
          bubble.height > 0 &&
          (dx / bubble.width).abs() > (dy / bubble.height).abs());
  final AxisDirection side = horizontal
      ? (dx < 0 ? AxisDirection.left : AxisDirection.right)
      : (dy < 0 ? AxisDirection.up : AxisDirection.down);
  final along = side == AxisDirection.up || side == AxisDirection.down;
  final length = along ? bubble.width : bubble.height;
  // The corners as drawn: a radius larger than half a side is cut down.
  final r = math.max(
    0.0,
    math.min(radius, math.min(bubble.width, bubble.height) / 2),
  );
  final hw = math.min(halfWidth, (length - 2 * r) / 2);
  if (hw < minTailHalfWidth) return null;
  final want = along ? target.dx - bubble.left : target.dy - bubble.top;
  final at = want.clamp(r + hw, length - r - hw).toDouble();
  return (side: side, at: at, halfWidth: hw);
}

/// A narrower tail is left out.
const minTailHalfWidth = 2.0;

/// The outline of a [size] bubble with corner [radius] and [tail] (none
/// when null), [length] long, its tip leaning toward [target] (local
/// coordinates) by at most its half width: one closed path, so fill and
/// border have no seam.
Path bubblePath(
  Size size,
  BubbleTail? tail, {
  required double radius,
  required double length,
  required Offset target,
}) {
  final body = Path()
    ..addRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
    );
  if (tail == null) return body;
  final halfWidth = tail.halfWidth;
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
    this.targetNow,
    required this.color,
    required this.borderColor,
    required this.shadowColor,
    this.radius = 12,
    this.axis,
    super.child,
  });

  final Offset? target;

  /// Instead of [target], asked at each paint: for a bubble that scrolls
  /// along with what it points at.
  final Offset? Function()? targetNow;

  /// How the bubble sits by Mori: above or below it (vertical), beside it
  /// (horizontal); the tail goes on that axis.
  final Axis? axis;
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
        targetNow: targetNow,
        color: color,
        borderColor: borderColor,
        shadowColor: shadowColor,
        radius: radius,
        axis: axis,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderTailedBubble renderObject,
  ) {
    renderObject
      ..target = target
      ..targetNow = targetNow
      ..color = color
      ..borderColor = borderColor
      ..shadowColor = shadowColor
      ..radius = radius
      ..axis = axis;
  }
}

class RenderTailedBubble extends RenderProxyBox {
  RenderTailedBubble({
    required this._target,
    this._targetNow,
    required this._color,
    required this._borderColor,
    required this._shadowColor,
    required this._radius,
    this._axis,
  });

  Axis? _axis;
  set axis(Axis? v) {
    if (v == _axis) return;
    _axis = v;
    markNeedsPaint();
  }

  Offset? _target;
  set target(Offset? v) {
    if (v == _target) return;
    _target = v;
    markNeedsPaint();
  }

  Offset? Function()? _targetNow;
  set targetNow(Offset? Function()? v) {
    if (v == _targetNow) return;
    _targetNow = v;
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
    final now = _targetNow;
    final target = now == null ? _target : now();
    final local = target == null ? null : target - localToGlobal(Offset.zero);
    final tail = local == null
        ? null
        : bubbleTail(
            Offset.zero & size,
            local,
            radius: _radius,
            halfWidth: TailedBubble.tailHalfWidth,
            axis: _axis,
          );
    lastTail = tail;
    var path = bubblePath(
      size,
      tail,
      radius: _radius,
      length: TailedBubble.tailLength,
      target: local ?? Offset.zero,
    );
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
