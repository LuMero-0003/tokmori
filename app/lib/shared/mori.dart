import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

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

/// Walking speed in logical px/s per stage.
double moriSpeed(MoriStage s) => switch (s) {
  MoriStage.calm => 40,
  MoriStage.puffed => 28,
  MoriStage.bursting => 16,
  MoriStage.asleep => 0,
};

/// Mori the hamster. With [roam] it walks left and right along the bottom
/// of its box; asleep it naps in the right corner. Tap shows [summary].
class Mori extends StatefulWidget {
  const Mori({
    super.key,
    required this.stage,
    required this.summary,
    this.height = 64,
    this.roam = true,
  });

  final MoriStage stage;
  final String summary;
  final double height;
  final bool roam;

  @override
  State<Mori> createState() => _MoriState();
}

class _MoriState extends State<Mori> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  double _elapsed = 0;
  double _x = 0;
  double _dir = 1;
  double _maxX = 0;
  bool _bubble = false;
  Timer? _bubbleTimer;

  bool get _moving => widget.roam && widget.stage != MoriStage.asleep;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _syncTicker();
  }

  @override
  void didUpdateWidget(Mori old) {
    super.didUpdateWidget(old);
    _syncTicker();
  }

  void _syncTicker() {
    if (_moving && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    } else if (!_moving && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration now) {
    final dt = (now - _last).inMicroseconds / 1e6;
    _last = now;
    if (dt <= 0) return;
    // Clamp long gaps (window was hidden and the ticker muted).
    final step = math.min(dt, 0.1);
    setState(() {
      _elapsed += step;
      _x += _dir * moriSpeed(widget.stage) * step;
      if (_x >= _maxX) {
        _x = _maxX;
        _dir = -1;
      } else if (_x <= 0) {
        _x = 0;
        _dir = 1;
      }
    });
  }

  void _showBubble() {
    _bubbleTimer?.cancel();
    setState(() => _bubble = true);
    _bubbleTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _bubble = false);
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
    final asset = _moving
        ? MoriSprites.walk(widget.stage, (_elapsed * 6).floor())
        : MoriSprites.idle(widget.stage);
    Widget sprite = Image.asset(
      asset,
      width: h,
      height: h,
      filterQuality: FilterQuality.none,
      isAntiAlias: false,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => SizedBox.square(dimension: h),
    );
    // The sprites face right.
    if (_moving && _dir < 0) {
      sprite = Transform.flip(flipX: true, child: sprite);
    }
    if (_moving && widget.stage == MoriStage.bursting) {
      sprite = Transform.rotate(
        angle: math.sin(_elapsed * math.pi * 4) * 3 * math.pi / 180,
        alignment: Alignment.bottomCenter,
        child: sprite,
      );
    }
    sprite = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _showBubble,
      child: sprite,
    );

    if (!widget.roam) {
      return Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.bottomCenter,
        children: [
          sprite,
          if (_bubble)
            Positioned(
              bottom: h,
              child: _Bubble(text: widget.summary),
            ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        _maxX = math.max(0, c.maxWidth - h);
        final x = widget.stage == MoriStage.asleep
            ? _maxX
            : _x.clamp(0, _maxX).toDouble();
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(left: x, bottom: 0, child: sprite),
            if (_bubble)
              Positioned(
                left: math.min(x, math.max(0, c.maxWidth - 260)),
                bottom: h + 2,
                child: _Bubble(text: widget.summary),
              ),
          ],
        );
      },
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: DecoratedBox(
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
      ),
    );
  }
}
