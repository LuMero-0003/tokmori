import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'theme.dart';

/// Ring colour for a window: green/yellow/red by used percent, grey if stale.
/// Also used by legend dots and asserted directly in tests.
Color ringColorFor(double usedPercent, {required bool stale}) =>
    colorForLevel(levelFor(usedPercent, stale: stale));

/// `42%` with the percent rounded; remaining when [showRemaining].
String percentText(double usedPercent, {bool showRemaining = false}) {
  final v = showRemaining ? 100 - usedPercent : usedPercent;
  return '${v.round()}%';
}

/// Layered ring: outer = shortest window, optional inner = longest.
/// Rings start at 12 o'clock and fill clockwise with the used share.
class UsageRing extends StatelessWidget {
  const UsageRing({
    super.key,
    required this.selection,
    required this.stale,
    this.showRemaining = false,
    this.size = 120,
    this.showCenter = true,
  });

  final RingSelection selection;
  final bool stale;
  final bool showRemaining;
  final double size;

  /// The widget mode's mini rings draw their own label.
  final bool showCenter;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final outer = selection.outer;
    final inner = selection.inner;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _RingPainter(
          outer: outer?.usedPercent,
          inner: inner?.usedPercent,
          stale: stale,
          track: palette.track,
          showRemaining: showRemaining,
        ),
        child: !showCenter || outer == null
            ? null
            : Center(
                child: Padding(
                  padding: EdgeInsets.all(size * 0.2),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          percentText(
                            outer.usedPercent,
                            showRemaining: showRemaining,
                          ),
                          style: TextStyle(
                            fontSize: size * 0.2,
                            fontWeight: FontWeight.w800,
                            color: stale ? palette.mutedText : palette.text,
                            height: 1.1,
                          ),
                        ),
                        Text(
                          showRemaining ? '${outer.label} 남음' : outer.label,
                          style: TextStyle(
                            fontSize: size * 0.085,
                            color: palette.mutedText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.outer,
    required this.inner,
    required this.stale,
    required this.track,
    required this.showRemaining,
  });

  final double? outer;
  final double? inner;
  final bool stale;
  final Color track;
  final bool showRemaining;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    final center = size.center(Offset.zero);
    final outerStroke = side * 0.075;
    final innerStroke = side * 0.06;
    final gap = side * 0.035;
    final outerRadius = side / 2 - outerStroke / 2;
    final innerRadius = outerRadius - outerStroke / 2 - gap - innerStroke / 2;

    _ring(canvas, center, outerRadius, outerStroke, outer);
    if (inner != null) {
      _ring(canvas, center, innerRadius, innerStroke, inner);
    }
  }

  void _ring(
    Canvas canvas,
    Offset center,
    double radius,
    double stroke,
    double? used,
  ) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track;
    canvas.drawCircle(center, radius, trackPaint);
    if (used == null) return;
    final shown = showRemaining ? 100 - used : used;
    if (shown <= 0) return;
    final sweep = 2 * math.pi * (shown.clamp(0, 100) / 100);
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = ringColorFor(used, stale: stale);
    canvas.drawArc(rect, -math.pi / 2, sweep, false, arcPaint);
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.outer != outer ||
      old.inner != inner ||
      old.stale != stale ||
      old.track != track ||
      old.showRemaining != showRemaining;
}
