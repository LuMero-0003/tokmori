import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../shared/motion.dart';
import '../shared/provider_meta.dart';
import '../shared/refresh_glyph.dart';
import '../shared/theme.dart';
import '../shared/usage_motion.dart';
import '../shared/usage_ring.dart';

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

    return Material(
      type: MaterialType.transparency,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: widget.onDoubleTap,
        onSecondaryTapUp: widget.onSecondaryTap == null
            ? null
            : (d) => widget.onSecondaryTap!(d.globalPosition),
        onPanStart: widget.onDragStart == null
            ? null
            : (_) => widget.onDragStart!(),
        child: Padding(
          padding: const EdgeInsets.all(WidgetLayout.outer),
          child: DecoratedBox(
            // Opaque inside the rounded card so text never washes out over
            // the desktop; only the corners outside it are transparent.
            decoration: BoxDecoration(
              color: palette.background,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: palette.divider),
              boxShadow: [BoxShadow(color: palette.shadow, blurRadius: 4)],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: WidgetLayout.inner,
              ),
              child: Row(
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
                              style: textStyle.copyWith(
                                color: palette.mutedText,
                              ),
                            ),
                          )
                        : Row(
                            mainAxisAlignment: n >= 3
                                ? MainAxisAlignment.start
                                : MainAxisAlignment.spaceEvenly,
                            children: [
                              for (var i = 0; i < n; i++)
                                SizedBox(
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
                            ],
                          ),
                  ),
                  const SizedBox(width: WidgetLayout.gap),
                  SizedBox(
                    width: WidgetLayout.clock,
                    child: Tooltip(
                      message: cached ? '이전 값 기준 리셋 시각' : '',
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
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
                                if (head.isNotEmpty)
                                  Text(head, style: textStyle),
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
            ),
          ),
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
    final name = providerName(provider);

    final String tip;
    if (snap == null) {
      tip = '$name · 불러오는 중';
    } else if (outer == null) {
      tip = '$name · $copy';
    } else {
      final pct = percentText(outer.usedPercent, showRemaining: showRemaining);
      final reset = formatCountdown(outer.resetAt, now);
      tip = [
        name,
        '${outer.label} $pct ${showRemaining ? '남음' : '사용'}',
        if (reset.isNotEmpty) reset == '곧 갱신' ? reset : '$reset 뒤 리셋',
        if (copy != null) copy.toString(),
      ].join(' · ');
    }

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

    return Tooltip(
      message: tip,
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
