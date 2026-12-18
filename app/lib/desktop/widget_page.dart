import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../shared/provider_meta.dart';
import '../shared/theme.dart';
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
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final now = ref.watch(clockProvider)().toUtc();
    final snaps = ref.watch(snapshotsProvider).value ?? const {};
    final visible = [
      for (final id in widget.providers)
        if (snaps[id] != null) snaps[id]!,
    ];
    final countdown = widgetCountdown(visible, now);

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
          padding: const EdgeInsets.all(4),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: palette.background.withValues(alpha: 0.96),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: palette.divider),
              boxShadow: [BoxShadow(color: palette.shadow, blurRadius: 4)],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  if (widget.mori != null)
                    SizedBox(width: 60, height: 60, child: widget.mori),
                  if (widget.mori != null) const SizedBox(width: 4),
                  Expanded(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (final id in widget.providers)
                          _MiniRing(
                            provider: id,
                            snapshot: snaps[id],
                            showRemaining: widget.showRemaining,
                          ),
                      ],
                    ),
                  ),
                  if (countdown.isNotEmpty)
                    Container(
                      constraints: const BoxConstraints(maxWidth: 72),
                      padding: const EdgeInsets.only(left: 4),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.schedule_rounded,
                              size: 20,
                              color: TokColors.accent,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              countdown,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: palette.text,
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
    required this.provider,
    required this.snapshot,
    required this.showRemaining,
  });

  final ProviderId provider;
  final ProviderSnapshot? snapshot;
  final bool showRemaining;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final snap = snapshot;
    final outer = snap == null ? null : selectRings(snap.windows).outer;
    final stale = snap == null || snap.status != SnapshotStatus.ok;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 40,
          child: Stack(
            alignment: Alignment.center,
            children: [
              UsageRing(
                selection: RingSelection(outer: outer),
                stale: stale,
                showRemaining: showRemaining,
                size: 40,
                showCenter: false,
              ),
              Text(
                outer == null
                    ? '–'
                    : percentText(
                        outer.usedPercent,
                        showRemaining: showRemaining,
                      ),
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: stale ? palette.mutedText : palette.text,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 2),
        Text(
          providerInitial(provider),
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: palette.text,
          ),
        ),
      ],
    );
  }
}
