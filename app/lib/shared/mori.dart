import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'mori_manifest.dart';
import 'mori_motion.dart';
import 'mori_sprites.dart';
import 'provider_meta.dart';
import 'theme.dart';
import 'usage_ring.dart';

/// "Codex 5시간 한도 87%, 35분 뒤 리셋" for the highest window among readable
/// snapshots; "아직 사용량을 못 읽었어요" when there is none.
String moriSummary(Map<ProviderId, ProviderSnapshot> snaps, DateTime now) {
  ProviderSnapshot? best;
  UsageWindow? top;
  for (final id in ProviderId.values) {
    final s = snaps[id];
    if (s == null ||
        (s.status != SnapshotStatus.ok && s.status != SnapshotStatus.stale)) {
      continue;
    }
    for (final w in s.windows) {
      if (top == null || w.usedPercent > top.usedPercent) {
        top = w;
        best = s;
      }
    }
  }
  if (top == null || best == null) return '아직 사용량을 못 읽었어요';
  final head =
      '${providerName(best.provider)} ${top.label} 한도 ${percentText(top.usedPercent)}';
  final left = formatCountdown(top.resetAt, now);
  if (left.isEmpty) return head;
  if (left == '곧 갱신') return '$head, 곧 리셋';
  return '$head, $left 뒤 리셋';
}

/// Fetch time of the newest successful snapshot, or null. Passed to
/// [Mori.lookUpKey] so Mori glances at the panels when new data lands.
DateTime? latestFetch(Iterable<ProviderSnapshot> snaps) {
  DateTime? out;
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok) continue;
    if (out == null || s.fetchedAt.isAfter(out)) out = s.fetchedAt;
  }
  return out;
}

/// Mori the hamster, a pixel-art sprite driven by [MoriMotion]. With [roam]
/// it walks left and right along the bottom of its box and stands, blinks,
/// fidgets and looks up in between; asleep it naps in the right corner.
/// Without [roam] it stays put but keeps its idle moves. Tap shows
/// [summary].
class Mori extends StatefulWidget {
  const Mori({
    super.key,
    required this.stage,
    required this.summary,
    this.height = 64,
    this.roam = true,
    this.lookUpKey,
    this.manifest,
    this.random,
  });

  final MoriStage stage;
  final String summary;
  final double height;
  final bool roam;

  /// Changes whenever new usage data arrives; each change makes Mori look
  /// up at the panels (see [latestFetch]).
  final Object? lookUpKey;

  /// Sprite manifest; defaults to the one [MoriSprites.load] read at
  /// startup (loaded on demand if it has not been).
  final MoriManifest? manifest;

  /// For tests.
  final math.Random? random;

  @override
  State<Mori> createState() => _MoriState();
}

class _MoriState extends State<Mori> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  MoriMotion? _motion;
  bool _reduced = false;
  final _bubble = OverlayPortalController();
  Timer? _bubbleTimer;
  final _precached = <MoriStage>{};

  /// Longest step of the animation clock: a ticker muted while the window
  /// was hidden resumes where it stopped instead of jumping ahead.
  static const _maxStepMs = 100.0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    final m = widget.manifest ?? MoriSprites.manifest;
    if (m != null) _motion = _makeMotion(m);
  }

  MoriMotion _makeMotion(MoriManifest m) => MoriMotion(
    manifest: m,
    stage: widget.stage,
    roam: widget.roam,
    random: widget.random,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_motion == null) {
      MoriSprites.load(DefaultAssetBundle.of(context)).then((m) {
        if (!mounted || m == null || _motion != null) return;
        setState(() => _motion = _makeMotion(m));
        _precache(widget.stage);
        _syncTicker();
      });
    }
    _precache(widget.stage);
    _syncTicker();
  }

  @override
  void didUpdateWidget(Mori old) {
    super.didUpdateWidget(old);
    final m = _motion;
    if (m != null) {
      m.setStage(widget.stage);
      m.roam = widget.roam;
      if (widget.lookUpKey != old.lookUpKey && widget.lookUpKey != null) {
        m.requestLookUp();
      }
    }
    if (widget.stage != old.stage) _precache(widget.stage);
    _syncTicker();
  }

  void _precache(MoriStage stage) {
    final m = _motion?.manifest;
    if (m == null || !_precached.add(stage)) return;
    for (final f in m.files(stage).toSet()) {
      unawaited(precacheImage(AssetImage(MoriSprites.path(f)), context));
    }
  }

  void _syncTicker() {
    final run = _motion != null && !_reduced;
    if (run && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1000;
    _last = elapsed;
    final m = _motion;
    if (m == null || dt <= 0) return;
    if (m.advance(math.min(dt, _maxStepMs))) setState(() {});
  }

  void _showBubble() {
    _bubbleTimer?.cancel();
    _bubble.show();
    _bubbleTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) _bubble.hide();
    });
  }

  @override
  void dispose() {
    _bubbleTimer?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.height;
    final m = _motion;
    if (m == null) return SizedBox.square(dimension: h);

    // Whole physical pixels per art pixel, so the nearest-neighbour
    // scaling stays crisp; one art pixel is [unit] logical px.
    final n = m.manifest.frameSize;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final unit = math.max(1, (h * dpr / n).round()) / dpr;
    final size = n * unit;
    final file = _reduced ? m.restFrame(widget.stage).file : m.frame.file;

    Widget sprite = Image.asset(
      MoriSprites.path(file),
      width: size,
      height: size,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.none,
      isAntiAlias: false,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => SizedBox.square(dimension: size),
    );
    // The sprites face right.
    if (m.facing < 0) sprite = Transform.flip(flipX: true, child: sprite);
    sprite = OverlayPortal.overlayChildLayoutBuilder(
      controller: _bubble,
      overlayChildBuilder: (context, info) => Positioned.fill(
        child: IgnorePointer(
          child: CustomSingleChildLayout(
            delegate: _BubbleLayout(
              MatrixUtils.transformRect(
                info.childPaintTransform,
                Offset.zero & info.childSize,
              ),
            ),
            child: _Bubble(text: widget.summary),
          ),
        ),
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _showBubble,
        child: sprite,
      ),
    );

    if (!widget.roam) {
      return SizedBox.square(
        dimension: h,
        child: OverflowBox(
          minWidth: size,
          maxWidth: size,
          minHeight: size,
          maxHeight: size,
          alignment: Alignment.bottomCenter,
          child: sprite,
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        final maxX = (c.maxWidth / unit).floor() - n;
        m.setMaxX(maxX);
        // Reduced motion never reaches a loop point, so place a sleeping
        // Mori in its corner here.
        final x = _reduced && widget.stage == MoriStage.asleep
            ? math.max(0, maxX)
            : m.smoothX;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            // Snapped to whole physical pixels so the sprite stays crisp.
            Positioned(
              left: (x * unit * dpr).round() / dpr,
              bottom: 0,
              child: sprite,
            ),
          ],
        );
      },
    );
  }
}

/// Puts the speech bubble above Mori, or below or beside it when there is
/// no room, always inside the window.
class _BubbleLayout extends SingleChildLayoutDelegate {
  _BubbleLayout(this.anchor);

  /// Mori's sprite in overlay coordinates.
  final Rect anchor;

  static const margin = 4.0;
  static const gap = 2.0;

  /// Below this much room above and below, the bubble goes beside Mori.
  static const minVertical = 48.0;
  static const maxWidth = 260.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) {
    var w = math.min(maxWidth, c.maxWidth - 2 * margin);
    final vertical = math.max(
      anchor.top - gap - margin,
      c.maxHeight - margin - anchor.bottom - gap,
    );
    if (vertical < minVertical) {
      final side = math.max(
        c.maxWidth - margin - anchor.right - gap,
        anchor.left - gap - margin,
      );
      if (side >= 120) w = math.min(w, side);
    }
    return BoxConstraints(
      maxWidth: math.max(0, w),
      maxHeight: math.max(0, c.maxHeight - 2 * margin),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    double clampX(double v) =>
        v.clamp(margin, math.max(margin, size.width - margin - child.width));
    double clampY(double v) =>
        v.clamp(margin, math.max(margin, size.height - margin - child.height));

    final above = anchor.top - gap - child.height;
    if (above >= margin) {
      return Offset(clampX(anchor.center.dx - child.width / 2), above);
    }
    final below = anchor.bottom + gap;
    if (below + child.height <= size.height - margin) {
      return Offset(clampX(anchor.center.dx - child.width / 2), below);
    }
    // Beside Mori, on whichever side has room.
    final y = clampY(anchor.center.dy - child.height / 2);
    final right = anchor.right + gap;
    if (right + child.width <= size.width - margin) return Offset(right, y);
    final left = anchor.left - gap - child.width;
    if (left >= margin) return Offset(left, y);
    return Offset(clampX(right), y);
  }

  @override
  bool shouldRelayout(_BubbleLayout old) => old.anchor != anchor;
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: TokColors.accent.withValues(alpha: 0.6)),
        boxShadow: [BoxShadow(color: palette.shadow, blurRadius: 8)],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: palette.text,
          ),
        ),
      ),
    );
  }
}
