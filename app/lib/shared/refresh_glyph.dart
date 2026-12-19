import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// `refresh_rounded` that turns clockwise (one turn per [Motion.spin]) while
/// [busy], then settles on the nearest upright position in [Motion.tap].
/// Under reduced motion a still hourglass stands in while busy.
///
/// With [confirm] a check stands in for [confirmShown] once busy ends (a
/// manual refresh finished); it pops in, or just appears under reduced
/// motion.
class RefreshGlyph extends StatefulWidget {
  const RefreshGlyph({
    super.key,
    required this.busy,
    this.size = 24,
    this.color,
    this.idleIcon = Icons.refresh_rounded,
    this.confirm = false,
  });

  static const confirmShown = Duration(milliseconds: 900);

  final bool busy;
  final bool confirm;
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
  bool _confirming = false;
  Timer? _confirmEnd;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = Motion.reduced(context);
    _sync();
  }

  @override
  void didUpdateWidget(RefreshGlyph old) {
    super.didUpdateWidget(old);
    if (old.busy != widget.busy) {
      if (old.busy && widget.confirm) {
        _confirmEnd?.cancel();
        _confirming = true;
        _c
          ..stop()
          ..value = 0;
        _confirmEnd = Timer(RefreshGlyph.confirmShown, () {
          if (mounted) setState(() => _confirming = false);
        });
      } else if (widget.busy) {
        _confirmEnd?.cancel();
        _confirming = false;
      }
      _sync();
    }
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
    _confirmEnd?.cancel();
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
    final Widget glyph;
    if (_confirming) {
      final check = Icon(
        Icons.check_rounded,
        key: const ValueKey('done'),
        size: widget.size,
        color: color,
        semanticLabel: '갱신 완료',
      );
      glyph = _reduced
          ? check
          : TweenAnimationBuilder<double>(
              key: const ValueKey('done'),
              tween: Tween(begin: 0.6, end: 1),
              duration: Motion.base,
              curve: Motion.enter,
              builder: (_, v, child) => Transform.scale(scale: v, child: child),
              child: check,
            );
    } else {
      glyph = KeyedSubtree(key: const ValueKey('spin'), child: _spinner(color));
    }
    return AnimatedSwitcher(
      duration: _reduced ? Duration.zero : Motion.fast,
      child: glyph,
    );
  }

  Widget _spinner(Color? color) {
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
