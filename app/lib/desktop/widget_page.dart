import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../shared/motion.dart';
import '../shared/provider_meta.dart';
import '../shared/refresh_glyph.dart';
import '../shared/theme.dart';
import '../shared/usage_lines.dart';
import '../shared/usage_motion.dart';
import '../shared/usage_ring.dart';
import 'window_controller.dart' show widgetSize;

/// "리셋 35분" for the soonest reset among windows at 50 % or more, else the
/// soonest overall; "" when no window has a reset time.
String widgetCountdown(Iterable<ProviderSnapshot> snaps, DateTime now) {
  DateTime? soonestHot;
  DateTime? soonest;
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok && s.status != SnapshotStatus.stale) {
      continue;
    }
    for (final w in s.windows) {
      final r = w.resetAt;
      if (r == null) continue;
      if (soonest == null || r.isBefore(soonest)) soonest = r;
      if (w.usedPercent >= 50 &&
          (soonestHot == null || r.isBefore(soonestHot))) {
        soonestHot = r;
      }
    }
  }
  final pick = soonestHot ?? soonest;
  if (pick == null) return '';
  final text = formatCountdown(pick, now);
  return text == '곧 갱신' ? text : '리셋 $text';
}

/// Whether the reset [widgetCountdown] picks comes from an old (cached)
/// value, marked with a history icon next to the clock.
bool widgetCountdownCached(Iterable<ProviderSnapshot> snaps) {
  ProviderSnapshot? hotOwner;
  ProviderSnapshot? owner;
  DateTime? soonestHot;
  DateTime? soonest;
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok && s.status != SnapshotStatus.stale) {
      continue;
    }
    for (final w in s.windows) {
      final r = w.resetAt;
      if (r == null) continue;
      if (soonest == null || r.isBefore(soonest)) {
        soonest = r;
        owner = s;
      }
      if (w.usedPercent >= 50 &&
          (soonestHot == null || r.isBefore(soonestHot))) {
        soonestHot = r;
        hotOwner = s;
      }
    }
  }
  final s = hotOwner ?? owner;
  return s != null && s.status != SnapshotStatus.ok;
}

/// Widget geometry (motion spec §7 P0): 4 outside for the shadow, 8 inside,
/// so 296 wide = Mori 60 + 4 + rings 52×3 + 4 + clock 72.
abstract final class WidgetLayout {
  static const outer = 4.0;
  static const inner = 8.0;
  static const mori = 60.0;
  static const ringSlot = 52.0;
  static const ring = 46.0;
  static const clock = 72.0;
  static const gap = 4.0;
}

/// The small always-visible desktop widget (320x120).
class WidgetPage extends ConsumerStatefulWidget {
  const WidgetPage({
    super.key,
    this.providers = ProviderId.values,
    this.showRemaining = false,
    this.mori,
    this.onDoubleTap,
    this.onSecondaryTap,
    this.onDragStart,
  });

  final List<ProviderId> providers;
  final bool showRemaining;

  /// Mori's slot on the left; omitted when Mori is off.
  final Widget? mori;
  final VoidCallback? onDoubleTap;

  /// Global position of the right-click.
  final ValueChanged<Offset>? onSecondaryTap;
  final VoidCallback? onDragStart;

  @override
  ConsumerState<WidgetPage> createState() => _WidgetPageState();
}

class _WidgetPageState extends ConsumerState<WidgetPage> {
  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final now = ref.watch(nowProvider).toUtc();
    final snaps = ref.watch(snapshotsProvider).value ?? const {};
    final busy = ref.watch(refreshingProvider);
    final visible = [
      for (final id in widget.providers)
        if (snaps[id] != null) snaps[id]!,
    ];
    final countdown = widgetCountdown(visible, now);
    final cached = widgetCountdownCached(visible);
    final n = widget.providers.length;
    final ringArea =
        WidgetLayout.ringSlot * 3 +
        (widget.mori == null ? WidgetLayout.mori + WidgetLayout.gap : 0);
    final textStyle = TextStyle(
      fontSize: 12,
      height: 16 / 12,
      fontWeight: FontWeight.w700,
      color: palette.text,
    );
    final (head, left) = switch (countdown) {
      '' => ('', ''),
      '곧 갱신' => ('곧 갱신', ''),
      _ => ('리셋', countdown.substring('리셋 '.length)),
    };

    final moriLeft = widget.mori == null
        ? 0.0
        : WidgetLayout.mori + WidgetLayout.gap;
    final hoverRing = _hoverRing;
    final (String, List<String>)? panel = hoverRing != null
        ? ringHoverInfo(
            hoverRing,
            snaps[hoverRing],
            now,
            showRemaining: widget.showRemaining,
          )
        : _hoverClock && n > 0
        ? (
            cached ? '리셋 시각 · 이전 값 기준' : '리셋 시각',
            resetHoverLines(widget.providers, snaps, now),
          )
        : null;

    final card = DecoratedBox(
      // Opaque inside the rounded card so text never washes out over
      // the desktop; only the corners outside it are transparent.
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: palette.divider),
        boxShadow: [BoxShadow(color: palette.shadow, blurRadius: 4)],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: WidgetLayout.inner),
        child: Stack(
          children: [
            Row(
              children: [
                if (widget.mori != null) ...[
                  RepaintBoundary(
                    child: SizedBox.square(
                      dimension: WidgetLayout.mori,
                      child: widget.mori,
                    ),
                  ),
                  const SizedBox(width: WidgetLayout.gap),
                ],
                SizedBox(
                  width: ringArea,
                  child: n == 0
                      ? Center(
                          child: Text(
                            '설정에서 서비스를 켜 주세요',
                            textAlign: TextAlign.center,
                            style: textStyle.copyWith(color: palette.mutedText),
                          ),
                        )
                      : Row(
                          mainAxisAlignment: n >= 3
                              ? MainAxisAlignment.start
                              : MainAxisAlignment.spaceEvenly,
                          children: [
                            for (var i = 0; i < n; i++)
                              MouseRegion(
                                onEnter: (_) =>
                                    _hover(ring: widget.providers[i]),
                                onExit: (_) => _hover(),
                                child: SizedBox(
                                  width: WidgetLayout.ringSlot,
                                  child: _MiniRing(
                                    key: ValueKey(widget.providers[i]),
                                    provider: widget.providers[i],
                                    snapshot: snaps[widget.providers[i]],
                                    showRemaining: widget.showRemaining,
                                    now: now,
                                    fillDelay: Motion.step * i,
                                  ),
                                ),
                              ),
                          ],
                        ),
                ),
                const SizedBox(width: WidgetLayout.gap),
                MouseRegion(
                  onEnter: (_) => _hover(clock: true),
                  onExit: (_) => _hover(),
                  child: SizedBox(
                    width: WidgetLayout.clock,
                    height: double.infinity,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            RefreshGlyph(
                              busy: busy,
                              size: 24,
                              color: TokColors.accent,
                              idleIcon: Icons.schedule_rounded,
                            ),
                            if (cached)
                              Padding(
                                padding: const EdgeInsets.only(left: 2),
                                child: Icon(
                                  Icons.history_rounded,
                                  size: 12,
                                  color: palette.mutedText,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        // Two fixed lines, so nothing moves when the
                        // text changes or disappears.
                        SizedBox(
                          height: 32,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (head.isNotEmpty) Text(head, style: textStyle),
                              if (left.isNotEmpty)
                                Text(
                                  left,
                                  maxLines: 1,
                                  overflow: TextOverflow.fade,
                                  softWrap: false,
                                  style: textStyle,
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            // Hover details inside the card (a tooltip would be cut off
            // by the small window).
            Positioned(
              left: moriLeft,
              top: 6,
              right: 0,
              bottom: 6,
              child: IgnorePointer(
                child: AnimatedSwitcher(
                  duration: Motion.of(context, Motion.fast),
                  switchInCurve: Motion.enter,
                  switchOutCurve: Motion.exit,
                  child: panel == null
                      ? const SizedBox.shrink()
                      : _HoverPanel(
                          key: ValueKey(panel.$1),
                          title: panel.$1,
                          lines: panel.$2,
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: MouseRegion(
        onExit: (_) => _dragging = false,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: widget.onDoubleTap,
          onSecondaryTapUp: widget.onSecondaryTap == null
              ? null
              : (d) => widget.onSecondaryTap!(d.globalPosition),
          onPanStart: widget.onDragStart == null
              ? null
              : (_) {
                  // No hover details while the widget is carried around;
                  // they come back once the pointer leaves it.
                  _hoverDelay?.cancel();
                  setState(() {
                    _dragging = true;
                    _hoverRing = null;
                    _hoverClock = false;
                  });
                  widget.onDragStart!();
                },
          // Laid out at 320x120 and scaled to the window: a resized widget
          // keeps its proportions (the runner keeps the aspect ratio).
          child: FittedBox(
            fit: BoxFit.fill,
            child: SizedBox(
              width: widgetSize.width,
              height: widgetSize.height,
              child: Padding(
                padding: const EdgeInsets.all(WidgetLayout.outer),
                child: card,
              ),
            ),
          ),
        ),
      ),
    );
  }

  ProviderId? _hoverRing;
  bool _hoverClock = false;
  bool _dragging = false;
  Timer? _hoverDelay;

  /// Shows the hover panel for a ring or the reset clock after a short
  /// pause (no flicker while the pointer crosses the widget); hides at
  /// once.
  void _hover({ProviderId? ring, bool clock = false}) {
    _hoverDelay?.cancel();
    if (_dragging) return;
    if (ring == null && !clock) {
      if (_hoverRing != null || _hoverClock) {
        setState(() {
          _hoverRing = null;
          _hoverClock = false;
        });
      }
      return;
    }
    final showing = _hoverRing != null || _hoverClock;
    void apply() {
      if (!mounted) return;
      setState(() {
        _hoverRing = ring;
        _hoverClock = clock;
      });
    }

    if (showing) {
      apply();
    } else {
      _hoverDelay = Timer(const Duration(milliseconds: 250), apply);
    }
  }

  @override
  void dispose() {
    _hoverDelay?.cancel();
    super.dispose();
  }
}

class _HoverPanel extends StatelessWidget {
  const _HoverPanel({super.key, required this.title, required this.lines});

  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    Widget line(String text, TextStyle style) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(text, maxLines: 1, softWrap: false, style: style),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: TokColors.accent.withValues(alpha: 0.5)),
        boxShadow: [BoxShadow(color: palette.shadow, blurRadius: 4)],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            line(
              title,
              TextStyle(
                fontSize: 12,
                height: 16 / 12,
                fontWeight: FontWeight.w800,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 2),
            for (final l in lines.take(4))
              line(
                l,
                TextStyle(
                  fontSize: 11,
                  height: 15 / 11,
                  fontWeight: FontWeight.w600,
                  color: palette.mutedText,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _MiniRing extends StatelessWidget {
  const _MiniRing({
    super.key,
    required this.provider,
    required this.snapshot,
    required this.showRemaining,
    required this.now,
    required this.fillDelay,
  });

  final ProviderId provider;
  final ProviderSnapshot? snapshot;
  final bool showRemaining;
  final DateTime now;
  final Duration fillDelay;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final snap = snapshot;
    final outer = snap == null ? null : selectRings(snap.windows).outer;
    final stale = snap != null && snap.status != SnapshotStatus.ok;
    final copy = snap == null ? null : statusCopy(snap, now);

    final Widget slot;
    if (snap != null && outer == null) {
      slot = Icon(copy!.icon, size: 20, color: palette.mutedText);
    } else {
      slot = Stack(
        alignment: Alignment.center,
        children: [
          UsageRing(
            selection: RingSelection(outer: outer),
            stale: stale,
            loading: snap == null,
            showRemaining: showRemaining,
            size: WidgetLayout.ring,
            stroke: snap == null ? 2 : 4.5,
            showCenter: false,
          ),
          if (outer == null)
            Text('—', style: _valueStyle(palette.mutedText))
          else
            UsagePercent(
              outer.id,
              style: _valueStyle(stale ? palette.mutedText : palette.text),
            ),
        ],
      );
    }

    return Semantics(
      label: providerName(provider),
      child: UsageAnimator(
        targets: usageTargets(
          [?outer],
          stale: stale,
          showRemaining: showRemaining,
        ),
        showRemaining: showRemaining,
        fillDelay: fillDelay,
        cachedOnly: stale,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: WidgetLayout.ring,
              child: Center(child: slot),
            ),
            const SizedBox(height: 2),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  providerInitial(provider),
                  style: TextStyle(
                    fontSize: 11,
                    height: 14 / 11,
                    fontWeight: FontWeight.w700,
                    color: palette.text,
                  ),
                ),
                if (copy != null && outer != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 2),
                    child: Icon(copy.icon, size: 12, color: palette.mutedText),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static TextStyle _valueStyle(Color color) => TextStyle(
    fontSize: 12,
    height: 14 / 12,
    fontWeight: FontWeight.w800,
    color: color,
  );
}
