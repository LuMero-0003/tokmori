import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'motion.dart';
import 'theme.dart';
import 'usage_motion.dart';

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
/// Rings start at 12 o'clock and fill clockwise with the displayed share
/// (used, or remaining). Values come from the enclosing [UsageScope] (a
/// card's [UsageAnimator]); without one the ring animates on its own.
class UsageRing extends StatelessWidget {
  const UsageRing({
    super.key,
    required this.selection,
    required this.stale,
    this.showRemaining = false,
    this.size = 120,
    this.showCenter = true,
    this.loading = false,
    this.emptyLabel,
    this.stroke,
  });

  final RingSelection selection;
  final bool stale;
  final bool showRemaining;
  final double size;

  /// The widget mode's mini rings draw their own label.
  final bool showCenter;

  /// No data yet: a dashed track and "—" instead of a 0 %.
  final bool loading;

  /// Read out for a [loading] ring that has no value for another reason
  /// (the widget's view has no window of its period); "불러오는 중"
  /// otherwise.
  final String? emptyLabel;

  /// Outer stroke; by default 14 at 180 px, scaled with [size].
  final double? stroke;

  @override
  Widget build(BuildContext context) {
    final view = _RingView(ring: this);
    if (UsageScope.maybeOf(context) != null) return view;
    return UsageAnimator(
      targets: usageTargets(
        [?selection.outer, ?selection.inner],
        stale: stale,
        showRemaining: showRemaining,
      ),
      showRemaining: showRemaining,
      innerId: selection.inner?.id,
      cachedOnly: stale,
      child: view,
    );
  }
}

class _RingView extends StatelessWidget {
  const _RingView({required this.ring});
  final UsageRing ring;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final scope = UsageScope.maybeOf(context)!;
    final outer = ring.selection.outer;
    final inner = ring.selection.inner;
    final size = ring.size;
    final big = size >= 140;
    final label = outer == null
        ? ''
        : ring.showRemaining
        ? '${outer.label} 남음'
        : outer.label;
    final muted = ring.stale || ring.loading;

    Widget? center;
    if (ring.showCenter && (outer != null || ring.loading)) {
      center = Center(
        child: Padding(
          padding: EdgeInsets.all(size * 0.16),
          // Large text shrinks to the inner circle instead of overflowing
          // it; the label still wraps at the circle's width.
          child: LayoutBuilder(
            builder: (context, c) => FittedBox(
              fit: BoxFit.scaleDown,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: c.maxWidth),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    outer == null
                        ? Text(
                            '—',
                            style: _numberStyle(size, palette.mutedText),
                          )
                        : FittedBox(
                            // Large text: smaller, never on two lines.
                            fit: BoxFit.scaleDown,
                            child: UsagePercent(
                              outer.id,
                              style: _numberStyle(
                                size,
                                muted ? palette.mutedText : palette.text,
                              ),
                            ),
                          ),
                    if (label.isNotEmpty)
                      AnimatedSwitcher(
                        duration: Motion.of(context, Motion.fast),
                        switchInCurve: Motion.blend,
                        switchOutCurve: Motion.blend,
                        child: Text(
                          label,
                          key: ValueKey(label),
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          style: TextStyle(
                            fontSize: big
                                ? (size * 14 / 180).clamp(14, 18)
                                : 12,
                            height: 18 / 14,
                            fontWeight: FontWeight.w600,
                            color: palette.mutedText,
                          ),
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

    return Semantics(
      label: outer == null
          ? (ring.loading ? ring.emptyLabel ?? '불러오는 중' : null)
          : '$label ${percentText(outer.usedPercent, showRemaining: ring.showRemaining)}'
                '${ring.showRemaining ? '' : ' 사용'}${ring.stale ? ', 이전 값' : ''}',
      excludeSemantics: true,
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: size,
          child: CustomPaint(
            painter: _RingPainter(
              timeline: scope.timeline,
              repaint: scope.ticks,
              outerId: outer?.id,
              innerId: inner?.id,
              track: palette.track,
              dash: palette.mutedText.withValues(alpha: 0.45),
              loading: ring.loading,
              outerStroke: ring.stroke ?? size * 14 / 180,
              innerStroke: (ring.stroke ?? size * 14 / 180) * 11 / 14,
              gap: (ring.stroke ?? size * 14 / 180) * 7 / 14,
            ),
            child: center,
          ),
        ),
      ),
    );
  }

  static TextStyle _numberStyle(double size, Color color) => TextStyle(
    fontSize: ringNumberSize(size),
    height: size >= 140 ? 36 / 32 : 26 / 22,
    fontWeight: FontWeight.w800,
    color: color,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.timeline,
    required Listenable repaint,
    required this.outerId,
    required this.innerId,
    required this.track,
    required this.dash,
    required this.loading,
    required this.outerStroke,
    required this.innerStroke,
    required this.gap,
  }) : super(repaint: repaint);

  final UsageTimeline timeline;
  final String? outerId;
  final String? innerId;
  final Color track;
  final Color dash;
  final bool loading;
  final double outerStroke;
  final double innerStroke;
  final double gap;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    final center = size.center(Offset.zero);
    final outerRadius = side / 2 - outerStroke / 2;
    final innerRadius = outerRadius - outerStroke / 2 - gap - innerStroke / 2;

    if (loading) {
      _dashes(canvas, center, outerRadius, math.min(3, outerStroke));
      return;
    }
    _ring(canvas, center, outerRadius, outerStroke, outerId);
    if (innerId != null) {
      _ring(canvas, center, innerRadius, innerStroke, innerId);
    }
  }

  /// 12 dashes of 18° with 12° gaps: "no data yet", never a 0 % ring.
  void _dashes(Canvas canvas, Offset center, double radius, double stroke) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = dash;
    const seg = math.pi / 10; // 18°
    const step = math.pi / 6; // 30°
    for (var i = 0; i < 12; i++) {
      canvas.drawArc(
        rect,
        -math.pi / 2 + i * step + 6 * math.pi / 180,
        seg,
        false,
        paint,
      );
    }
  }

  void _ring(
    Canvas canvas,
    Offset center,
    double radius,
    double stroke,
    String? id,
  ) {
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track;
    canvas.drawCircle(center, radius, trackPaint);
    if (id == null) return;
    final v = timeline.value(id);
    final color = timeline.color(id);
    if (v == null || color == null || v <= 0) return;
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = color;
    if (v >= 100) {
      canvas.drawCircle(center, radius, arcPaint);
      return;
    }
    final sweep = 2 * math.pi * (v / 100);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      sweep,
      false,
      arcPaint,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.timeline != timeline ||
      old.outerId != outerId ||
      old.innerId != innerId ||
      old.track != track ||
      old.dash != dash ||
      old.loading != loading ||
      old.outerStroke != outerStroke ||
      old.innerStroke != innerStroke ||
      old.gap != gap;
}

/// Centre number size for a ring of diameter [d]: 22 on small rings, 32 at
/// 180, growing with the ring up to 48.
double ringNumberSize(double d) =>
    d < 140 ? 22 : (d * 32 / 180).clamp(32.0, 48.0).roundToDouble();
