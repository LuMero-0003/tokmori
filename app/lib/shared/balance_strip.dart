import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'motion.dart';
import 'provider_meta.dart';
import 'refresh_glyph.dart';
import 'theme.dart';

/// Lowest a balance strip is (it grows with large text, never cuts it).
const balanceStripHeight = 60.0;

/// Narrowest a balance strip gets before the next one wraps to a new row.
const balanceStripMinWidth = 360.0;

/// Strips per row for [count] balance providers in [width].
int balanceStripColumns(double width, int count, {double gap = 12}) {
  final fit = ((width + gap) / (balanceStripMinWidth + gap)).floor();
  return math.max(1, math.min(count, fit));
}

/// A prepaid-balance provider (DeepSeek) on the dashboard: one low row
/// under the ring cards instead of a ring card. Name (full name on hover)
/// and "실험적" label, the balance with its parts, and the status on the
/// right (its hint on a second line and as a tooltip).
class BalanceStrip extends StatefulWidget {
  const BalanceStrip({
    super.key,
    required this.provider,
    this.snapshot,
    this.now,
    this.compact = false,
    this.onTap,
    this.onRefresh,
    this.refreshing = false,
    this.onSecondaryTap,
  });

  final ProviderId provider;
  final ProviderSnapshot? snapshot;
  final DateTime? now;
  final bool compact;

  /// Click on the strip (Mori tells the balance).
  final VoidCallback? onTap;

  /// Retry of a failed or old balance.
  final VoidCallback? onRefresh;
  final bool refreshing;

  /// Right-click, at this global position.
  final ValueChanged<Offset>? onSecondaryTap;

  @override
  State<BalanceStrip> createState() => _BalanceStripState();
}

class _BalanceStripState extends State<BalanceStrip> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final snap = widget.snapshot;
    final now = widget.now ?? DateTime.now().toUtc();
    final balances = snap?.balances ?? const <Balance>[];
    final stale = snap != null && snap.status != SnapshotStatus.ok;
    final copy = snap == null
        ? const StatusCopy('불러오는 중…', '', Icons.hourglass_empty_rounded)
        : statusCopy(snap, now);
    final muted = TextStyle(
      fontSize: 13,
      height: 18 / 13,
      fontWeight: FontWeight.w600,
      color: palette.mutedText,
    );

    final name = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          providerIcon(widget.provider),
          color: TokColors.accent,
          size: widget.compact ? 22 : 24,
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: providerFullName(widget.provider),
          child: Text(
            providerName(widget.provider),
            style: TextStyle(
              fontSize: widget.compact ? 16 : 17,
              height: 24 / 17,
              fontWeight: FontWeight.w800,
              color: palette.text,
            ),
          ),
        ),
        const SizedBox(width: 6),
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: palette.divider),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: Text('실험적', style: muted.copyWith(fontSize: 12)),
          ),
        ),
      ],
    );

    final amount = balances.isEmpty
        ? '잔액 —'
        : '잔액 ${balances.map((b) => balanceAmount(b.currency, b.total)).join(' · ')}';
    final parts = balances.map(balanceParts).join(' / ');
    final value = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          amount,
          key: const ValueKey('balance-amount'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 17,
            height: 22 / 17,
            fontWeight: FontWeight.w800,
            color: stale || balances.isEmpty ? palette.mutedText : palette.text,
          ),
        ),
        if (parts.isNotEmpty)
          Text(
            parts,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: muted.copyWith(fontSize: 12, height: 16 / 12),
          ),
      ],
    );

    final status = copy == null
        ? null
        : Tooltip(
            message: copy.detail.isEmpty
                ? copy.title
                : '${copy.title}\n${copy.detail}',
            child: Row(
              key: const ValueKey('balance-status'),
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(copy.icon, size: 16, color: palette.mutedText),
                const SizedBox(width: 6),
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        copy.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted.copyWith(color: palette.text),
                      ),
                      if (copy.detail.isNotEmpty)
                        Text(
                          copy.detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: muted.copyWith(fontSize: 12, height: 16 / 12),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );

    final canRetry =
        widget.onRefresh != null &&
        (snap?.status == SnapshotStatus.error ||
            snap?.status == SnapshotStatus.stale);

    final body = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: balanceStripHeight),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: widget.compact ? 12 : 16,
          vertical: 8,
        ),
        child: Row(
          children: [
            name,
            const SizedBox(width: 16),
            Flexible(flex: 3, fit: FlexFit.tight, child: value),
            if (status != null) ...[
              const SizedBox(width: 12),
              Flexible(flex: 4, child: status),
            ],
            if (canRetry) ...[
              const SizedBox(width: 4),
              SizedBox.square(
                dimension: 28,
                child: IconButton(
                  tooltip: '다시 시도',
                  padding: EdgeInsets.zero,
                  iconSize: 20,
                  onPressed: widget.refreshing ? null : widget.onRefresh,
                  icon: RefreshGlyph(
                    busy: widget.refreshing,
                    size: 20,
                    color: palette.mutedText,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );

    final fast = Motion.of(context, Motion.fast);
    final tap = widget.onTap;
    return MouseRegion(
      cursor: tap == null ? MouseCursor.defer : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tap,
        onSecondaryTapUp: widget.onSecondaryTap == null
            ? null
            : (d) => widget.onSecondaryTap!(d.globalPosition),
        onTapDown: tap == null ? null : (_) => setState(() => _pressed = true),
        onTapUp: tap == null ? null : (_) => setState(() => _pressed = false),
        onTapCancel: tap == null
            ? null
            : () => setState(() => _pressed = false),
        child: Semantics(
          button: tap != null,
          child: AnimatedScale(
            scale: _pressed ? 0.99 : 1,
            duration: Motion.of(context, Motion.tap),
            curve: Motion.blend,
            child: AnimatedContainer(
              duration: fast,
              curve: _hover ? Motion.enter : Motion.exit,
              decoration: BoxDecoration(
                color: palette.card,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: _hover
                      ? TokColors.accent.withValues(alpha: 0.40)
                      : palette.cardOutline,
                ),
                boxShadow: [
                  BoxShadow(
                    color: palette.shadow,
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: body,
            ),
          ),
        ),
      ),
    );
  }
}
