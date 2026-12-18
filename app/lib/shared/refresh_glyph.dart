import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// `refresh_rounded` that turns clockwise (one turn per [Motion.spin]) while
/// [busy], then settles on the nearest upright position in [Motion.tap].
/// Under reduced motion a still hourglass stands in while busy.
class RefreshGlyph extends StatefulWidget {
  const RefreshGlyph({
    super.key,
    required this.busy,
    this.size = 24,
    this.color,
    this.idleIcon = Icons.refresh_rounded,
  });

  final bool busy;
  final double size;
  final Color? color;

  /// Shown when not busy (the widget shows its clock there).
  final IconData idleIcon;

  @override
  State<RefreshGlyph> createState() => _RefreshGlyphState();
}

class _RefreshGlyphState extends State<RefreshGlyph>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: Motion.spin,
  );
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = Motion.reduced(context);
    _sync();
  }

  @override
  void didUpdateWidget(RefreshGlyph old) {
    super.didUpdateWidget(old);
    if (old.busy != widget.busy) _sync();
  }

  void _sync() {
    if (widget.busy && !_reduced) {
      _c.repeat();
    } else if (_c.value == 0) {
      _c.stop();
    } else if (_reduced) {
      _c.value = 0;
    } else {
      // Settle on the nearest upright position.
      _c
          .animateTo(
            _c.value >= 0.5 ? 1 : 0,
            duration: Motion.tap,
            curve: Motion.enter,
          )
          .whenComplete(() {
            if (mounted && !widget.busy) _c.value = 0;
          });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? IconTheme.of(context).color;
    if (widget.busy && _reduced) {
      return Icon(
        Icons.hourglass_empty_rounded,
        size: widget.size,
        color: color,
        semanticLabel: '갱신 중',
      );
    }
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final spinning = widget.busy || _c.isAnimating || _c.value != 0;
          return Transform.rotate(
            angle: _c.value * 2 * math.pi,
            child: Icon(
              spinning ? Icons.refresh_rounded : widget.idleIcon,
              size: widget.size,
              color: color,
            ),
          );
        },
      ),
    );
  }
}
