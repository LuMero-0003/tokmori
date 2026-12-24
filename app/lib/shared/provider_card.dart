import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'motion.dart';
import 'provider_meta.dart';
import 'refresh_glyph.dart';
import 'theme.dart';
import 'usage_motion.dart';
import 'usage_ring.dart';

/// Widest a dashboard card gets; fewer cards than fit are centred.
const maxCardWidth = 440.0;

/// Largest ring for a [window]: 180 up to 900x560, growing with the
/// smaller of its width and height factor to 280 at 1600x900.
double ringCapFor(Size window) {
  final byHeight = 180 + (window.height - 560) * 100 / 340;
  final byWidth = 180 + (window.width - 900) * 100 / 700;
  return (byHeight < byWidth ? byHeight : byWidth).clamp(180.0, 280.0);
}

/// Cards narrower than this (four in a row at 900 wide) wrap each limit
/// row's reset time under its name, and leave out the "실험적" label.
const narrowCardWidth = 250.0;

/// The wrapped reset lines of a card narrower than [narrowCardWidth]: the
/// two main limit rows and [extras] model rows (which may have a reset
/// time too).
double legendWrapExtra(double cardWidth, [int extras = 0]) =>
    cardWidth < narrowCardWidth ? 40 + 18.0 * extras : 0;

/// Ring diameter for a card (motion spec §7 P1): at most [ringCapFor] the
/// window, the card's inner width, and what the card height [minHeight]
/// leaves after the title, legend and [extras] rows; at least [minRing]
/// (140; less where balance strips share the height); even.
double cardRingSize({
  required double cardWidth,
  required double minHeight,
  int extras = 0,
  Size window = const Size(900, 560),
  double minRing = 140,
}) {
  final fromHeight =
      (minHeight - 152 - 24 * extras - legendWrapExtra(cardWidth, extras))
          .clamp(minRing, double.infinity);
  final d = [
    ringCapFor(window),
    cardWidth - 32,
    fromHeight.toDouble(),
  ].reduce((a, b) => a < b ? a : b);
  final even = (d / 2).floorToDouble() * 2;
  return even < 72 ? 72 : even;
}

/// The tallest a card grows on a large window: its content (title, ring
/// of [ring] px, legend with [extras] model rows: the 152 px of
/// [cardRingSize]) with half the ring as room around the ring. A window
/// up to 900x560 never reaches it, so its cards still fill the height.
double cardHeightCap({required double ring, int extras = 0}) =>
    ring * 1.5 + 152 + 24 * extras;

/// Legend height for a card with [extras] model rows: two 32 px rows and a
/// divider, then 24 px per extra row.
/// A card narrower than [narrowCardWidth] adds the wrapped reset lines.
double legendHeightFor(int extras, {double cardWidth = double.infinity}) =>
    65.0 + 24 * extras + legendWrapExtra(cardWidth, extras);

/// One provider: title, layered ring, legend rows, extras and status line.
/// With no [snapshot] yet it shows the loading state in the same frame
/// (dashed ring, "—", "불러오는 중…"), so the first values fill in place.
class ProviderCard extends StatefulWidget {
  const ProviderCard({
    super.key,
    this.snapshot,
    ProviderId? provider,
    this.showRemaining = false,
    this.now,
    this.ringSize = 178,
    this.compact = false,
    this.fillDelay = Duration.zero,
    this.legendHeight = 0,
    this.showExperimental = true,
    this.onTap,
    this.onRefresh,
    this.refreshing = false,
    this.onSecondaryTap,
    this.failPulse,
    this.copyOf = statusCopy,
    this.resetPassed = resetPassedText,
  }) : assert(snapshot != null || provider != null),
       _provider = provider;

  final ProviderSnapshot? snapshot;
  final ProviderId? _provider;
  final bool showRemaining;

  /// Diameter of the layered ring. The card has no LayoutBuilder so it can
  /// sit inside an IntrinsicHeight row; it needs a bounded height (spare
  /// height goes above and below the ring).
  final double ringSize;

  /// Small window: tighter padding and type.
  final bool compact;

  /// Delay of the first fill (the card's place in the stagger).
  final Duration fillDelay;

  /// Height reserved for the legend, so the rings and first legend rows of
  /// cards side by side line up (see [legendHeightFor]).
  final double legendHeight;

  /// The "실험적" label next to the name; off on narrow cards, where it
  /// would wrap the title (the tooltip says it instead).
  final bool showExperimental;

  /// Clock for countdowns; defaults to the current time.
  final DateTime? now;

  /// Click on the card (Mori tells this provider's usage).
  final VoidCallback? onTap;

  /// Refreshes this provider only: the retry button of a failed or old
  /// card.
  final VoidCallback? onRefresh;

  /// This provider is being refreshed (the retry button spins).
  final bool refreshing;

  /// Right-click on the card, at this global position.
  final ValueChanged<Offset>? onSecondaryTap;

  /// Changes when a manual refresh ended with this provider still failing:
  /// the status line pulses once (not under reduced motion).
  final int? failPulse;

  /// The wording for a snapshot without fresh values; the phone has its
  /// own.
  final StatusCopy? Function(ProviderSnapshot s, DateTime now) copyOf;

  /// Shown for a limit whose reset time has passed.
  final String resetPassed;

  ProviderId get provider => snapshot?.provider ?? _provider!;

  @override
  State<ProviderCard> createState() => _ProviderCardState();
}

class _ProviderCardState extends State<ProviderCard>
    with SingleTickerProviderStateMixin {
  bool _hover = false;
  bool _pressed = false;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: _pulseLength,
  );
  static const _pulseLength = Duration(milliseconds: 720);

  @override
  void didUpdateWidget(ProviderCard old) {
    super.didUpdateWidget(old);
    final s = widget.snapshot?.status;
    if (widget.failPulse != null &&
        widget.failPulse != old.failPulse &&
        (s == SnapshotStatus.error || s == SnapshotStatus.stale) &&
        !Motion.reduced(context)) {
      _pulse.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  /// The status line, under a tint that rises and fades once per pulse.
  Widget _pulsed(Widget child) => AnimatedBuilder(
    animation: _pulse,
    child: child,
    builder: (context, child) => DecoratedBox(
      key: const ValueKey('status-pulse'),
      decoration: BoxDecoration(
        color: TokColors.accent.withValues(
          alpha: _pulse.isAnimating
              ? 0.18 * math.sin(math.pi * _pulse.value)
              : 0,
        ),
        borderRadius: BorderRadius.circular(6),
      ),
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final snap = widget.snapshot;
    final now = widget.now ?? DateTime.now().toUtc();
    final compact = widget.compact;
    final stale = snap != null && showsStale(snap, now);
    final sel = selectRings(snap?.windows ?? const []);
    final copy = snap == null ? null : widget.copyOf(snap, now);
    final hint = snap == null ? null : graceHint(snap, now);
    final hasValues = sel.outer != null;
    // A prepaid balance (DeepSeek): amounts instead of a ring.
    final balances = snap?.balances ?? const <Balance>[];
    final plan = planDisplayName(snap?.plan);

    final title = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: providerName(widget.provider)),
          if (plan != null)
            TextSpan(
              text: ' · $plan',
              style: TextStyle(
                fontSize: compact ? 17 : 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          if (isExperimentalProvider(widget.provider) &&
              widget.showExperimental)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(left: 6),
                child: ExperimentalChip(
                  style: TextStyle(
                    fontSize: 12,
                    height: 16 / 12,
                    fontWeight: FontWeight.w600,
                    color: palette.mutedText,
                  ),
                  border: palette.divider,
                ),
              ),
            ),
        ],
      ),
      style: TextStyle(
        fontSize: compact ? 17 : 20,
        height: compact ? 24 / 17 : 28 / 20,
        fontWeight: compact ? FontWeight.w700 : FontWeight.w800,
        color: palette.text,
      ),
    );

    // The ring slot keeps its size in every state.
    final Widget ringSlot;
    final String slotKey;
    // Also while a balance loads: never a ring for it.
    if (balances.isNotEmpty ||
        snap == null && isBalanceProvider(widget.provider)) {
      slotKey = balances.isEmpty ? 'balance-loading' : 'balance';
      ringSlot = SizedBox.square(
        dimension: widget.ringSize,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '잔액',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: palette.mutedText,
              ),
            ),
            const SizedBox(height: 4),
            if (balances.isEmpty)
              Text(
                '—',
                style: TextStyle(
                  fontSize: widget.ringSize / 5,
                  fontWeight: FontWeight.w800,
                  color: palette.mutedText,
                ),
              ),
            for (final b in balances)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  balanceAmount(b.currency, b.total),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: balances.length > 1
                        ? widget.ringSize / 7
                        : widget.ringSize / 5,
                    fontWeight: FontWeight.w800,
                    color: stale ? palette.mutedText : palette.text,
                  ),
                ),
              ),
          ],
        ),
      );
    } else if (snap == null) {
      slotKey = 'loading';
      ringSlot = UsageRing(
        selection: const RingSelection(),
        stale: false,
        loading: true,
        size: widget.ringSize,
      );
    } else if (!hasValues) {
      slotKey = 'status';
      // Laid out at the slot's width and scaled down when a small ring or
      // large text makes it taller than the slot.
      ringSlot = SizedBox.square(
        dimension: widget.ringSize,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: widget.ringSize,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(copy!.icon, size: 28, color: palette.mutedText),
                const SizedBox(height: 8),
                Text(
                  copy.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    fontWeight: FontWeight.w700,
                    color: palette.text,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      slotKey = 'values';
      ringSlot = UsageRing(
        selection: sel,
        stale: stale,
        showRemaining: widget.showRemaining,
        size: widget.ringSize,
      );
    }

    final rows = <Widget>[];
    if (balances.isNotEmpty) {
      for (final b in balances) {
        rows.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              balanceParts(b),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 18 / 13,
                fontWeight: FontWeight.w600,
                color: palette.mutedText,
              ),
            ),
          ),
        );
      }
      if (copy != null) {
        rows.add(
          _pulsed(
            _StatusLine(
              icon: copy.icon,
              title: copy.title,
              detail: copy.detail,
            ),
          ),
        );
      }
    } else if (snap == null) {
      rows.add(
        _StatusLine(
          icon: Icons.hourglass_empty_rounded,
          title: '불러오는 중…',
          detail: '',
        ),
      );
    } else if (!hasValues) {
      rows.add(
        _pulsed(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              copy!.detail,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 18 / 13,
                fontWeight: FontWeight.w600,
                color: palette.mutedText,
              ),
            ),
          ),
        ),
      );
    } else {
      final outer = sel.outer!;
      final inner = sel.inner;
      rows.add(
        _LimitRow(
          key: const ValueKey('legend-outer'),
          window: outer,
          stale: stale,
          showRemaining: widget.showRemaining,
          now: now,
          resetPassed: widget.resetPassed,
        ),
      );
      if (inner != null) {
        rows
          ..add(Divider(height: 1, thickness: 1, color: palette.divider))
          ..add(
            _LimitRow(
              key: const ValueKey('legend-inner'),
              window: inner,
              stale: stale,
              showRemaining: widget.showRemaining,
              now: now,
              resetPassed: widget.resetPassed,
            ),
          );
      } else if (sel.extras.isEmpty) {
        rows
          ..add(Divider(height: 1, thickness: 1, color: palette.divider))
          ..add(
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 0, 6),
              child: Text(
                '${outer.label} 한도만 제공',
                style: TextStyle(
                  fontSize: 13,
                  height: 20 / 13,
                  fontWeight: FontWeight.w600,
                  color: palette.mutedText,
                ),
              ),
            ),
          );
      }
      for (final w in sel.extras) {
        rows.add(
          _LimitRow(
            key: ValueKey('extra-${w.id}'),
            window: w,
            stale: stale,
            showRemaining: widget.showRemaining,
            now: now,
            resetPassed: widget.resetPassed,
            extra: true,
          ),
        );
      }
      if (copy != null) {
        rows.add(
          _pulsed(
            _StatusLine(
              icon: copy.icon,
              title: copy.title,
              detail: copy.detail,
            ),
          ),
        );
      } else if (hint != null) {
        // Values kept through a passing failure: they stay as they are,
        // with one quiet line about the automatic retry.
        rows.add(
          _pulsed(
            _StatusLine(
              key: const ValueKey('grace-hint'),
              icon: Icons.schedule_rounded,
              title: hint,
              detail: '',
            ),
          ),
        );
      }
    }

    final canRetry =
        widget.onRefresh != null &&
        snap != null &&
        (snap.status == SnapshotStatus.error ||
            snap.status == SnapshotStatus.stale) &&
        !inGrace(snap, now);
    final retry = !canRetry
        ? null
        : SizedBox.square(
            dimension: compact ? 24 : 28,
            child: IconButton(
              tooltip: '다시 시도',
              padding: EdgeInsets.zero,
              iconSize: compact ? 18 : 20,
              onPressed: widget.refreshing ? null : widget.onRefresh,
              icon: RefreshGlyph(
                busy: widget.refreshing,
                size: compact ? 18 : 20,
                color: palette.mutedText,
              ),
            ),
          );

    final fast = Motion.of(context, Motion.fast);
    final body = Padding(
      padding: compact
          ? const EdgeInsets.all(12)
          : const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: compact ? 24 : 28),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Centred on the title row (28, compact 24); never taller
                // than it at the usual scales.
                SizedBox(
                  height: compact ? 24 : 28,
                  child: Center(
                    child: ProviderIcon(
                      widget.provider,
                      size: compact ? providerIconSmall : providerIconTitle,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Tooltip(
                      message:
                          isExperimentalProvider(widget.provider) &&
                              !widget.showExperimental
                          ? '${providerFullName(widget.provider)} · 실험적'
                          : providerFullName(widget.provider),
                      child: title,
                    ),
                  ),
                ),
                ?retry,
              ],
            ),
          ),
          const SizedBox(height: 12),
          // Free height goes above and below the ring in equal parts.
          Expanded(
            child: Center(
              child: AnimatedSwitcher(
                duration: fast,
                switchInCurve: Motion.enter,
                switchOutCurve: Motion.exit,
                child: KeyedSubtree(key: ValueKey(slotKey), child: ringSlot),
              ),
            ),
          ),
          SizedBox(height: compact ? 12 : 16),
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: widget.legendHeight),
            child: AnimatedSwitcher(
              duration: fast,
              switchInCurve: Motion.enter,
              switchOutCurve: Motion.exit,
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.topCenter,
                children: [...previous, ?current],
              ),
              child: Column(
                key: ValueKey(slotKey),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              ),
            ),
          ),
        ],
      ),
    );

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
            scale: _pressed ? 0.985 : 1,
            duration: Motion.of(context, Motion.tap),
            curve: Motion.blend,
            child: _decorated(palette, fast, snap, stale, sel, body),
          ),
        ),
      ),
    );
  }

  Widget _decorated(
    TokPalette palette,
    Duration fast,
    ProviderSnapshot? snap,
    bool stale,
    RingSelection sel,
    Widget body,
  ) {
    return AnimatedContainer(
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
      child: UsageAnimator(
        targets: usageTargets(
          snap?.windows ?? const [],
          stale: stale,
          showRemaining: widget.showRemaining,
        ),
        showRemaining: widget.showRemaining,
        fillDelay: widget.fillDelay,
        innerId: sel.inner?.id,
        cachedOnly: stale,
        child: body,
      ),
    );
  }
}

/// `● 5시간  42%  리셋 2시간 10분`: dot, name and number on one line; the
/// reset time follows, or wraps under the name when there is no room.
/// Nothing is cut off.
class _LimitRow extends StatelessWidget {
  const _LimitRow({
    super.key,
    required this.window,
    required this.stale,
    required this.showRemaining,
    required this.now,
    required this.resetPassed,
    this.extra = false,
  });

  final UsageWindow window;
  final bool stale;
  final bool showRemaining;
  final DateTime now;
  final String resetPassed;

  /// A model-specific limit under the rings: smaller and muted.
  final bool extra;

  /// On hover, when the reset is ("오늘 18:35"); nothing once it passed.
  Widget _resetTip(Widget child) {
    final r = window.resetAt;
    if (r == null || !r.isAfter(now)) return child;
    return Tooltip(message: resetClockLabel(r, now), child: child);
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final time = resetText(window, now, passed: resetPassed);
    final label = showRemaining && !extra ? '${window.label} 남음' : window.label;
    final nameStyle = TextStyle(
      fontSize: extra ? 13 : 14,
      height: extra ? 18 / 13 : 20 / 14,
      fontWeight: FontWeight.w600,
      color: extra ? palette.mutedText : palette.text,
    );
    final valueStyle = TextStyle(
      fontSize: extra ? 13 : 15,
      height: extra ? 18 / 13 : 20 / 15,
      fontWeight: extra ? FontWeight.w700 : FontWeight.w800,
      color: extra ? palette.mutedText : palette.text,
    );
    final timeStyle = TextStyle(
      fontSize: 13,
      height: extra ? 18 / 13 : 20 / 13,
      fontWeight: FontWeight.w600,
      color: palette.mutedText,
    );
    return Padding(
      padding: EdgeInsets.symmetric(vertical: extra ? 3 : 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 12,
            height: extra ? 18 : 20,
            child: Center(
              child: UsageDot(
                window.id,
                size: extra ? 6 : 10,
                fallback: ringColorFor(window.usedPercent, stale: stale),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 44),
                        child: Text(label, style: nameStyle),
                      ),
                    ),
                    const SizedBox(width: 4),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 40),
                      child: UsagePercent(
                        window.id,
                        style: valueStyle,
                        align: TextAlign.right,
                      ),
                    ),
                  ],
                ),
                if (time.isNotEmpty) _resetTip(Text(time, style: timeStyle)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "리셋 2시간 10분", "곧 갱신", "갱신 대기" (the reset time has passed:
/// the value waits for the next refresh) or "" without a reset time. Time
/// never resets a value.
String resetText(
  UsageWindow w,
  DateTime now, {
  String passed = resetPassedText,
}) {
  final left = formatCountdown(w.resetAt, now);
  if (left == resetPassedText) return passed;
  return left.isEmpty || left == resetSoonText ? left : '리셋 $left';
}

/// A 16 px icon with a line or two of muted text (loading, old values).
class _StatusLine extends StatelessWidget {
  const _StatusLine({
    super.key,
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final style = TextStyle(
      fontSize: 13,
      height: 18 / 13,
      fontWeight: FontWeight.w600,
      color: palette.mutedText,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 16, color: palette.mutedText),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: style),
                if (detail.isNotEmpty) Text(detail, style: style),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
