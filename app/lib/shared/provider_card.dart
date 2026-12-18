import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'provider_meta.dart';
import 'theme.dart';
import 'usage_ring.dart';

/// One provider: title, layered ring, legend rows, extras and status line.
class ProviderCard extends StatelessWidget {
  const ProviderCard({
    super.key,
    required this.snapshot,
    this.showRemaining = false,
    this.now,
    this.ringSize = 132,
  });

  final ProviderSnapshot snapshot;
  final bool showRemaining;

  /// Diameter of the layered ring. The card itself has no LayoutBuilder so
  /// it can sit inside an IntrinsicHeight row.
  final double ringSize;

  /// Clock for countdowns; defaults to the current time.
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final now = this.now ?? DateTime.now().toUtc();
    final stale = snapshot.status != SnapshotStatus.ok;
    final sel = selectRings(snapshot.windows);
    final plan = planLabel(snapshot.plan);
    final title = plan == null
        ? providerName(snapshot.provider)
        : '${providerName(snapshot.provider)} · $plan';

    final outer = sel.outer;
    final inner = sel.inner;
    final status = snapshot.status == SnapshotStatus.ok
        ? ''
        : statusText(snapshot);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: palette.shadow,
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  providerIcon(snapshot.provider),
                  color: TokColors.accent,
                  size: 22,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: palette.text,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Center(
              child: UsageRing(
                selection: sel,
                stale: stale,
                showRemaining: showRemaining,
                size: ringSize,
              ),
            ),
            const SizedBox(height: 12),
            if (outer != null)
              _LegendRow(
                key: const ValueKey('legend-outer'),
                window: outer,
                stale: stale,
                showRemaining: showRemaining,
                now: now,
              ),
            if (inner != null) ...[
              Divider(height: 10, thickness: 1, color: palette.divider),
              _LegendRow(
                key: const ValueKey('legend-inner'),
                window: inner,
                stale: stale,
                showRemaining: showRemaining,
                now: now,
              ),
            ],
            if (outer != null && inner == null && sel.extras.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 18),
                child: Text(
                  '${outer.label} 한도만 제공',
                  style: TextStyle(fontSize: 12, color: palette.mutedText),
                ),
              ),
            for (final w in sel.extras)
              _ExtraRow(
                window: w,
                stale: stale,
                showRemaining: showRemaining,
                now: now,
              ),
            if (status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      snapshot.status == SnapshotStatus.stale
                          ? Icons.history_rounded
                          : Icons.info_outline_rounded,
                      size: 15,
                      color: palette.mutedText,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        status,
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.mutedText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.color, {this.size = 9});
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// `● 5시간 42% · 리셋 2시간 10분`
class _LegendRow extends StatelessWidget {
  const _LegendRow({
    super.key,
    required this.window,
    required this.stale,
    required this.showRemaining,
    required this.now,
  });

  final UsageWindow window;
  final bool stale;
  final bool showRemaining;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final countdown = formatCountdown(window.resetAt, now);
    final label = showRemaining ? '${window.label} 남음' : window.label;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          _Dot(ringColorFor(window.usedPercent, stale: stale)),
          const SizedBox(width: 9),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$label ',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  TextSpan(
                    text: percentText(
                      window.usedPercent,
                      showRemaining: showRemaining,
                    ),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  if (countdown.isNotEmpty)
                    TextSpan(
                      text: countdown == '곧 갱신'
                          ? ' · 곧 갱신'
                          : ' · 리셋 $countdown',
                      style: TextStyle(color: palette.mutedText),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13.5, color: palette.text),
            ),
          ),
        ],
      ),
    );
  }
}

/// `· 주간 · Fable 5%` for windows that are not on the rings.
class _ExtraRow extends StatelessWidget {
  const _ExtraRow({
    required this.window,
    required this.stale,
    required this.showRemaining,
    required this.now,
  });

  final UsageWindow window;
  final bool stale;
  final bool showRemaining;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final countdown = formatCountdown(window.resetAt, now);
    final pct = percentText(window.usedPercent, showRemaining: showRemaining);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          const SizedBox(width: 2),
          _Dot(ringColorFor(window.usedPercent, stale: stale), size: 6),
          const SizedBox(width: 11),
          Flexible(
            child: Text(
              '${window.label} $pct',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: palette.mutedText),
            ),
          ),
          if (countdown.isNotEmpty)
            Text(
              ' · $countdown',
              style: TextStyle(fontSize: 12, color: palette.mutedText),
            ),
        ],
      ),
    );
  }
}
