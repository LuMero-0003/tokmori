import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'motion.dart';
import 'theme.dart';
import 'usage_ring.dart';

/// What one limit should show: the displayed share [value] (used, or
/// remaining in remaining mode) and its colour (always from the used share).
@immutable
class UsageTarget {
  const UsageTarget(this.value, this.color);
  final double value;
  final Color color;

  @override
  bool operator ==(Object other) =>
      other is UsageTarget && other.value == value && other.color == color;

  @override
  int get hashCode => Object.hash(value, color);
}

/// Displayed value of a used percent: itself, or 100 − it when remaining.
double displayedPercent(double used, {required bool showRemaining}) =>
    showRemaining ? 100 - used : used;

/// Targets for [windows], keyed by window id. The colour comes from the
/// unrounded used percent, so "13% 남음" of an 87 % window stays red.
Map<String, UsageTarget> usageTargets(
  Iterable<UsageWindow> windows, {
  required bool stale,
  required bool showRemaining,
}) => {
  for (final w in windows)
    w.id: UsageTarget(
      displayedPercent(w.usedPercent, showRemaining: showRemaining),
      ringColorFor(w.usedPercent, stale: stale),
    ),
};

class _Track {
  _Track({
    required this.from,
    required this.to,
    required this.colorFrom,
    required this.colorTo,
    required this.start,
    required this.valueMs,
    required this.colorMs,
    required this.curve,
    required this.firstFill,
  });

  final double from;
  final double to;
  final Color colorFrom;
  final Color colorTo;
  final double start;
  final double valueMs;
  final double colorMs;
  final Curve curve;
  final bool firstFill;

  double get end => start + math.max(valueMs, colorMs);

  double _progress(double t, double ms) {
    if (ms <= 0 || t >= start + ms) return 1;
    if (t <= start) return 0;
    return (t - start) / ms;
  }

  double valueAt(double t) =>
      from + (to - from) * curve.transform(_progress(t, valueMs));

  Color colorAt(double t) => Color.lerp(
    colorFrom,
    colorTo,
    Motion.blend.transform(_progress(t, colorMs)),
  )!;
}

/// The values of one card's limits over time (motion spec §2), keyed by
/// window id. Pure: the caller moves the clock with [seek] (in ms).
///
/// - The first value of a card fills from 0 after a delay, in its final
///   colour ([Motion.fill], enter curve; the inner ring 48 ms later).
/// - A new value tweens from what is drawn now ([Motion.change]); the colour
///   cross-fades ([Motion.base]). A change half way restarts from there.
/// - The same target again changes nothing; [snap] shows the end at once.
/// - Limits added later appear at once; different ids never tween.
class UsageTimeline {
  final _tracks = <String, _Track>{};
  double _now = 0;

  double get now => _now;
  void seek(double t) => _now = t;

  double get endMs =>
      _tracks.values.fold(0, (m, k) => math.max(m, k.end));
  bool get settled => _now >= endMs;
  bool get isEmpty => _tracks.isEmpty;

  double? value(String id) => _tracks[id]?.valueAt(_now);
  Color? color(String id) => _tracks[id]?.colorAt(_now);

  /// True while a first fill has not visibly started: the number shows "—"
  /// until it rounds to more than 0 (a real 0 shows "0%" at once).
  bool waiting(String id) {
    final k = _tracks[id];
    if (k == null || !k.firstFill) return false;
    if (_now < k.start) return true;
    return k.valueAt(_now).round() == 0 && k.to.round() > 0;
  }

  /// Moves to [targets]. [delayMs] delays a first fill (stagger); the
  /// [innerId] limit starts two steps later. [blend] uses the in-out curve
  /// (a switch between used and remaining).
  void retarget(
    Map<String, UsageTarget> targets, {
    double delayMs = 0,
    String? innerId,
    bool snap = false,
    bool blend = false,
  }) {
    final first = _tracks.isEmpty;
    _tracks.removeWhere((id, _) => !targets.containsKey(id));
    for (final MapEntry(key: id, value: target) in targets.entries) {
      final old = _tracks[id];
      if (snap) {
        _tracks[id] = _still(target);
        continue;
      }
      if (old == null) {
        if (!first) {
          _tracks[id] = _still(target);
          continue;
        }
        final step = Motion.step.inMilliseconds.toDouble();
        _tracks[id] = _Track(
          from: 0,
          to: target.value,
          colorFrom: target.color,
          colorTo: target.color,
          start: _now + delayMs + (id == innerId ? step * 2 : 0),
          valueMs: Motion.fill.inMilliseconds.toDouble(),
          colorMs: 0,
          curve: Motion.enter,
          firstFill: true,
        );
        continue;
      }
      if (old.to == target.value && old.colorTo == target.color) continue;
      _tracks[id] = _Track(
        from: old.valueAt(_now),
        to: target.value,
        colorFrom: old.colorAt(_now),
        colorTo: target.color,
        start: _now,
        valueMs: Motion.change.inMilliseconds.toDouble(),
        colorMs: Motion.base.inMilliseconds.toDouble(),
        curve: blend ? Motion.blend : Motion.enter,
        firstFill: false,
      );
    }
  }

  _Track _still(UsageTarget t) => _Track(
    from: t.value,
    to: t.value,
    colorFrom: t.color,
    colorTo: t.color,
    start: _now,
    valueMs: 0,
    colorMs: 0,
    curve: Motion.linear,
    firstFill: false,
  );
}

/// Drives a [UsageTimeline] for its subtree (one card, or one mini ring)
/// and hands it down through [UsageScope]. Painters and numbers listen to
/// it; nothing above them rebuilds while it runs. A muted ticker (hidden
/// window) jumps to the end when shown again.
class UsageAnimator extends StatefulWidget {
  const UsageAnimator({
    super.key,
    required this.targets,
    required this.child,
    this.showRemaining = false,
    this.fillDelay = Duration.zero,
    this.innerId,
    this.cachedOnly = false,
  });

  final Map<String, UsageTarget> targets;
  final bool showRemaining;

  /// Delay of the first fill (the card's place in the stagger).
  final Duration fillDelay;
  final String? innerId;

  /// The first values are a cache (stale): drawn at once, no fill.
  final bool cachedOnly;
  final Widget child;

  @override
  State<UsageAnimator> createState() => _UsageAnimatorState();
}

class _UsageAnimatorState extends State<UsageAnimator>
    with SingleTickerProviderStateMixin {
  final _timeline = UsageTimeline();
  final _tick = _Tick();
  late final Ticker _ticker = createTicker(_onTick);
  double _base = 0;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = Motion.reduced(context);
    if (!_started) {
      _started = true;
      _retarget(snap: reduced || widget.cachedOnly);
    } else if (reduced && !_timeline.settled) {
      // Reduced motion now: everything in flight goes to its end.
      _timeline.seek(_timeline.endMs);
      _ticker.stop();
      _tick.notify();
    }
  }

  @override
  void didUpdateWidget(UsageAnimator old) {
    super.didUpdateWidget(old);
    if (!mapEquals(old.targets, widget.targets)) {
      _retarget(
        snap: Motion.reduced(context) ||
            (_timeline.isEmpty && widget.cachedOnly),
        blend: old.showRemaining != widget.showRemaining,
      );
    }
  }

  void _retarget({required bool snap, bool blend = false}) {
    _timeline.retarget(
      widget.targets,
      delayMs: widget.fillDelay.inMicroseconds / 1000,
      innerId: widget.innerId,
      snap: snap,
      blend: blend,
    );
    _tick.notify();
    if (_timeline.settled) {
      _ticker.stop();
    } else if (!_ticker.isActive) {
      _base = _timeline.now;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    _timeline.seek(_base + elapsed.inMicroseconds / 1000);
    _tick.notify();
    if (_timeline.settled) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _tick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => UsageScope(
    timeline: _timeline,
    ticks: _tick,
    child: widget.child,
  );
}

class _Tick extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// The running [UsageTimeline] of the enclosing [UsageAnimator]. [ticks]
/// fires on every frame it moves (for `CustomPainter.repaint` and
/// [ListenableBuilder]).
class UsageScope extends InheritedWidget {
  const UsageScope({
    super.key,
    required this.timeline,
    required this.ticks,
    required super.child,
  });

  final UsageTimeline timeline;
  final Listenable ticks;

  static UsageScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UsageScope>();

  @override
  bool updateShouldNotify(UsageScope old) =>
      old.timeline != timeline || old.ticks != ticks;
}

/// "42%" counting with its ring, or "—" while the first fill waits.
class UsagePercent extends StatelessWidget {
  const UsagePercent(this.id, {super.key, required this.style, this.align});

  final String id;
  final TextStyle style;
  final TextAlign? align;

  @override
  Widget build(BuildContext context) {
    final scope = UsageScope.maybeOf(context);
    if (scope == null) return Text('—', style: style, textAlign: align);
    return ListenableBuilder(
      listenable: scope.ticks,
      builder: (context, _) => Text(
        percentLabel(scope.timeline, id),
        style: style.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
        textAlign: align,
      ),
    );
  }
}

/// "42%" for [id] in [tl] (rounded once per frame), "—" while waiting.
String percentLabel(UsageTimeline tl, String id) {
  final v = tl.value(id);
  if (v == null || tl.waiting(id)) return '—';
  return '${v.clamp(0, 100).round()}%';
}

/// A legend dot in its limit's current colour.
class UsageDot extends StatelessWidget {
  const UsageDot(this.id, {super.key, required this.size, this.fallback});

  final String id;
  final double size;
  final Color? fallback;

  @override
  Widget build(BuildContext context) {
    final scope = UsageScope.maybeOf(context);
    Widget dot(Color c) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: c, shape: BoxShape.circle),
    );
    if (scope == null) return dot(fallback ?? TokColors.stale);
    return ListenableBuilder(
      listenable: scope.ticks,
      builder: (context, _) =>
          dot(scope.timeline.color(id) ?? fallback ?? TokColors.stale),
    );
  }
}
