import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../shared/motion.dart';
import '../shared/provider_meta.dart';
import '../shared/refresh_glyph.dart';
import '../settings.dart' show WidgetPeriod;
import '../shared/theme.dart';
import '../shared/usage_motion.dart';
import '../shared/usage_period.dart';
import '../shared/usage_ring.dart';
import 'window_controller.dart' show widgetSize;

/// The reset the widget shows: among reset times still ahead at [now], the
/// soonest of windows at 50 % or more, else the soonest overall (review
/// A5: one already past is never picked over them); only when every one
/// has passed, the soonest of those ("갱신 대기"). Null when no window has
/// a reset time.
({ProviderSnapshot owner, DateTime at})? widgetReset(
  Iterable<ProviderSnapshot> snaps,
  DateTime now,
) {
  ({ProviderSnapshot owner, DateTime at})? hot;
  ({ProviderSnapshot owner, DateTime at})? any;
  ({ProviderSnapshot owner, DateTime at})? past;
  bool sooner(DateTime r, ({ProviderSnapshot owner, DateTime at})? than) =>
      than == null || r.isBefore(than.at);
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok && s.status != SnapshotStatus.stale) {
      continue;
    }
    for (final w in s.windows) {
      final r = w.resetAt;
      if (r == null) continue;
      if (!r.isAfter(now)) {
        if (sooner(r, past)) past = (owner: s, at: r);
        continue;
      }
      if (sooner(r, any)) any = (owner: s, at: r);
      if (w.usedPercent >= 50 && sooner(r, hot)) hot = (owner: s, at: r);
    }
  }
  return hot ?? any ?? past;
}

/// "리셋 35분" for [widgetReset]; "" when there is none.
String widgetCountdown(Iterable<ProviderSnapshot> snaps, DateTime now) {
  final pick = widgetReset(snaps, now);
  if (pick == null) return '';
  final text = formatCountdown(pick.at, now);
  return text == resetSoonText || text == resetPassedText ? text : '리셋 $text';
}

/// Widget geometry (motion spec §7 P0): 4 outside for the shadow, 8 inside,
/// so 296 wide = Mori 60 + 4 + rings 52×3 + 4 + clock 72.
abstract final class WidgetLayout {
  static const outer = 4.0;

  /// The card's corner radius (the runner resizes along it).
  static const radius = 22.0;
  static const inner = 8.0;
  static const mori = 60.0;
  static const ringSlot = 50.0;
  static const ring = 46.0;

  /// With four services (DeepSeek on): 40×4 still clears Mori and the
  /// clock on the 296 wide card.
  static const ringSlot4 = 40.0;
  static const ring4 = 38.0;

  /// With five services (OpenCode Go and DeepSeek on): 32×5 = 160, the
  /// most that stays centred between Mori and the clock.
  static const ringSlot5 = 32.0;
  static const ring5 = 30.0;
  static const clock = 68.0;
  static const gap = 4.0;

  /// Height of a ring's letter row (2 gap + 14 text).
  static const labelBelow = 16.0;

  /// Above the reset clock its provider (13) and 4 gap; below it 2 gap and
  /// the time (15): the same height, so the clock sits on the centre line
  /// like the ring circles and the block keeps 16 px from the card's edges.
  static const clockLabel = 17.0;
}

/// The small always-visible desktop widget (320x120).
class WidgetPage extends ConsumerStatefulWidget {
  const WidgetPage({
    super.key,
    this.providers = limitProviderIds,
    this.showRemaining = false,
    this.period = WidgetPeriod.fiveHour,
    this.onPeriodTap,
    this.mori,
    this.onDoubleTap,
    this.onSecondaryTap,
    this.onDragStart,
    this.onRingTap,
    this.onResetTap,
    this.updateVersion,
    this.onUpdateTap,
  });

  final List<ProviderId> providers;
  final bool showRemaining;

  /// The rings and the reset clock show only limits of this length.
  final WidgetPeriod period;

  /// Click on the "5시간" / "주간" label over the rings (switches [period]).
  final VoidCallback? onPeriodTap;

  /// Mori's slot on the left; omitted when Mori is off.
  final Widget? mori;
  final VoidCallback? onDoubleTap;

  /// Global position of the right-click.
  final ValueChanged<Offset>? onSecondaryTap;
  final VoidCallback? onDragStart;

  /// Click on a provider's ring (Mori tells its usage).
  final ValueChanged<ProviderId>? onRingTap;

  /// Click on the reset clock (Mori tells every reset time).
  final VoidCallback? onResetTap;

  /// An update can be installed (see `updateOffered`): a small dot in the
  /// card's top-right corner.
  final String? updateVersion;

  /// Click on the update dot (Mori tells how to install it).
  final VoidCallback? onUpdateTap;

  @override
  ConsumerState<WidgetPage> createState() => _WidgetPageState();
}

class _WidgetPageState extends ConsumerState<WidgetPage> {
  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final now = ref.watch(nowProvider).toUtc();
    final all = ref.watch(snapshotsProvider).value ?? const {};
    // Only the windows of the viewed period, everywhere below.
    final snaps = {
      for (final e in all.entries) e.key: periodView(e.value, widget.period),
    };
    final busy = ref.watch(refreshingProvider);
    final visible = [
      for (final id in widget.providers)
        if (snaps[id] != null) snaps[id]!,
    ];
    final reset = widgetReset(visible, now);
    final cached = reset != null && reset.owner.status != SnapshotStatus.ok;
    final n = widget.providers.length;
    final slotW = n >= 5
        ? WidgetLayout.ringSlot5
        : n == 4
        ? WidgetLayout.ringSlot4
        : WidgetLayout.ringSlot;
    final ringD = n >= 5
        ? WidgetLayout.ring5
        : n == 4
        ? WidgetLayout.ring4
        : WidgetLayout.ring;
    final textStyle = TextStyle(
      fontSize: 12,
      height: 16 / 12,
      fontWeight: FontWeight.w700,
      color: palette.text,
    );
    final smallStyle = TextStyle(
      fontSize: 10,
      height: 13 / 10,
      fontWeight: FontWeight.w600,
      color: palette.mutedText,
    );

    // One line that shrinks instead of overflowing.
    Widget fitLine(String text, TextStyle style) => SizedBox(
      height: style.fontSize! * style.height!,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(text, maxLines: 1, softWrap: false, style: style),
      ),
    );

    // A double click counts only on one target: each ring, the clock, Mori
    // and the card's background have their own detector, so two quick
    // clicks on different rings are two clicks, not a double click.
    // Dragging and right-clicking are handled once for the whole widget
    // (the outer detector below), wherever they start.
    Widget tappable(Widget child, VoidCallback? onTap, String label) =>
        onTap == null
        ? GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTap: widget.onDoubleTap,
            child: child,
          )
        : Semantics(
            button: true,
            label: label,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTap,
                onDoubleTap: widget.onDoubleTap,
                child: child,
              ),
            ),
          );

    // Like a ring cell: the clock where a circle's centre is, the provider
    // whose reset it is above it and the time below.
    final clock = SizedBox(
      key: const ValueKey('widget-reset'),
      width: WidgetLayout.clock,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Fixed lines, so nothing moves when the text changes or goes.
          fitLine(
            reset == null ? '' : providerName(reset.owner.provider),
            smallStyle,
          ),
          const SizedBox(height: WidgetLayout.clockLabel - 13),
          SizedBox.square(
            dimension: WidgetLayout.ring,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                RefreshGlyph(
                  busy: busy,
                  size: 30,
                  color: TokColors.accent,
                  idleIcon: Icons.schedule_rounded,
                ),
                if (cached)
                  Positioned(
                    right: 0,
                    top: 2,
                    child: Icon(
                      Icons.history_rounded,
                      size: 12,
                      color: palette.mutedText,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: WidgetLayout.clockLabel - 15),
          fitLine(
            reset == null ? '' : formatCountdown(reset.at, now),
            textStyle.copyWith(height: 15 / 12),
          ),
        ],
      ),
    );

    final rings = n == 0
        ? SizedBox(
            width: WidgetLayout.ringSlot * 3,
            child: Text(
              '설정에서 서비스를 켜 주세요',
              textAlign: TextAlign.center,
              maxLines: 2,
              style: textStyle.copyWith(color: palette.mutedText),
            ),
          )
        : Row(
            key: const ValueKey('widget-rings'),
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < n; i++)
                tappable(
                  SizedBox(
                    width: slotW,
                    child: Padding(
                      // As tall below the circle as above: the letter
                      // (2 + 14) is balanced by empty space on top.
                      padding: const EdgeInsets.only(
                        top: WidgetLayout.labelBelow,
                      ),
                      child: _MiniRing(
                        key: ValueKey(widget.providers[i]),
                        provider: widget.providers[i],
                        snapshot: snaps[widget.providers[i]],
                        missing:
                            _missing(
                              all[widget.providers[i]],
                              snaps[widget.providers[i]],
                            )
                            ? '${periodLabel(widget.period)} 한도 없음'
                            : null,
                        showRemaining: widget.showRemaining,
                        now: now,
                        fillDelay: Motion.step * i,
                        size: ringD,
                      ),
                    ),
                  ),
                  widget.onRingTap == null
                      ? null
                      : () => widget.onRingTap!(widget.providers[i]),
                  providerName(widget.providers[i]),
                ),
            ],
          );

    // Mori at the left end, the rings as one group on the widget's centre,
    // the reset clock at the right end; all on the vertical centre line.
    final card = DecoratedBox(
      // Opaque inside the rounded card so text never washes out over
      // the desktop; only the corners outside it are transparent.
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(WidgetLayout.radius),
        border: Border.all(color: palette.divider),
        boxShadow: [BoxShadow(color: palette.shadow, blurRadius: 4)],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: WidgetLayout.inner),
        child: Stack(
          alignment: Alignment.center,
          children: [
            // The card's background (anything not a ring, the clock or
            // Mori): its own double click.
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: widget.onDoubleTap,
              ),
            ),
            Row(
              children: [
                if (widget.mori != null)
                  GestureDetector(
                    onDoubleTap: widget.onDoubleTap,
                    child: RepaintBoundary(
                      child: SizedBox.square(
                        dimension: WidgetLayout.mori,
                        child: widget.mori,
                      ),
                    ),
                  ),
                const Spacer(),
                tappable(clock, n == 0 ? null : widget.onResetTap, '리셋 시각'),
              ],
            ),
            rings,
            // "5시간" / "주간" over the rings, on the line of the provider
            // name over the clock: a column as tall as the clock's, its
            // first line in the same style.
            if (n > 0)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _PeriodLabel(
                    period: widget.period,
                    onTap: widget.onPeriodTap,
                    style: smallStyle,
                    hoverStyle: smallStyle.copyWith(color: palette.text),
                    hoverColor: palette.track,
                  ),
                  const SizedBox(
                    height:
                        WidgetLayout.clockLabel -
                        _PeriodLabel.height +
                        WidgetLayout.ring +
                        WidgetLayout.clockLabel,
                  ),
                ],
              ),
            if (widget.updateVersion != null)
              Positioned(
                top: 0,
                right: 0,
                child: tappable(
                  SizedBox.square(
                    key: const ValueKey('widget-update'),
                    dimension: 16,
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: TokColors.accent,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: palette.background,
                            width: 1.5,
                          ),
                        ),
                        child: const SizedBox.square(dimension: 9),
                      ),
                    ),
                  ),
                  widget.onUpdateTap,
                  '새 버전 ${widget.updateVersion} 설치 가능',
                ),
              ),
          ],
        ),
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapUp: widget.onSecondaryTap == null
            ? null
            : (d) => widget.onSecondaryTap!(d.globalPosition),
        onPanStart: widget.onDragStart == null
            ? null
            : (_) => widget.onDragStart!(),
        // Laid out at 320x120 and scaled to the window: a resized widget
        // keeps its proportions (the runner keeps the aspect ratio).
        child: LayoutBuilder(
          builder: (context, c) => FittedBox(
            fit: BoxFit.fill,
            child: MediaQuery(
              // Physical pixels per layout pixel in here, so pixel art
              // (Mori) picks whole physical pixels per art pixel at any
              // widget size.
              data: MediaQuery.of(context).copyWith(
                devicePixelRatio: scaledPixelRatio(
                  MediaQuery.devicePixelRatioOf(context),
                  c.maxWidth,
                  widgetSize.width,
                ),
              ),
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
      ),
    );
  }
}

/// [all] has values the period's view [shown] leaves out entirely.
bool _missing(ProviderSnapshot? all, ProviderSnapshot? shown) =>
    all != null &&
    shown != null &&
    all.windows.isNotEmpty &&
    shown.windows.isEmpty &&
    shown.balances.isEmpty;

/// The widget's "5시간" / "주간" label: a button that switches the view
/// (click, Enter or Space), with a hover and focus state. A drag that
/// starts on it does not move the window.
class _PeriodLabel extends StatefulWidget {
  const _PeriodLabel({
    required this.period,
    required this.onTap,
    required this.style,
    required this.hoverStyle,
    required this.hoverColor,
  });

  /// The text line (13, as the provider name over the clock) and the gap
  /// below it, which is part of the click target.
  static const height = 13.0;
  static const width = 56.0;

  final WidgetPeriod period;
  final VoidCallback? onTap;
  final TextStyle style;
  final TextStyle hoverStyle;
  final Color hoverColor;

  @override
  State<_PeriodLabel> createState() => _PeriodLabelState();
}

class _PeriodLabelState extends State<_PeriodLabel> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    final label = periodLabel(widget.period);
    final other = widget.period == WidgetPeriod.weekly ? '5시간 보기' : '주간 보기';
    final lit = onTap != null && (_hover || _focus);
    final style = lit ? widget.hoverStyle : widget.style;
    final text = AnimatedSwitcher(
      duration: Motion.of(context, Motion.base),
      switchInCurve: Motion.blend,
      switchOutCurve: Motion.blend,
      child: SizedBox(
        key: ValueKey(widget.period),
        height: _PeriodLabel.height,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, maxLines: 1, softWrap: false, style: style),
        ),
      ),
    );
    final box = SizedBox(
      width: _PeriodLabel.width,
      height: _PeriodLabel.height,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          if (lit)
            Positioned(
              left: 6,
              right: 6,
              top: -2,
              bottom: -2,
              child: DecoratedBox(
                key: const ValueKey('period-hover'),
                decoration: BoxDecoration(
                  color: widget.hoverColor,
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
            ),
          text,
        ],
      ),
    );
    if (onTap == null) return box;
    return Semantics(
      container: true,
      button: true,
      label: label,
      tooltip: other,
      excludeSemantics: true,
      child: Tooltip(
        message: other,
        excludeFromSemantics: true,
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          // Hover from the pointer itself: the focus manager's highlight
          // mode (touch after a tap) does not matter for a mouse over it.
          onShowFocusHighlight: (v) => setState(() => _focus = v),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                onTap();
                return null;
              },
            ),
          },
          child: MouseRegion(
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              // Claims a drag that starts here, so the widget's own drag
              // (the window move) never sees it: the label is a control.
              onPanStart: (_) {},
              child: box,
            ),
          ),
        ),
      ),
    );
  }
}

/// Physical pixels per layout pixel inside a box laid out [layoutWidth]
/// wide and scaled to [width] logical pixels on a [dpr] screen.
double scaledPixelRatio(double dpr, double width, double layoutWidth) =>
    width.isFinite && width > 0 ? dpr * width / layoutWidth : dpr;

class _MiniRing extends StatelessWidget {
  const _MiniRing({
    super.key,
    required this.provider,
    required this.snapshot,
    required this.showRemaining,
    required this.now,
    required this.fillDelay,
    this.missing,
    this.size = WidgetLayout.ring,
  });

  final ProviderId provider;
  final ProviderSnapshot? snapshot;

  /// The snapshot has values, but none of the widget's period: an empty
  /// ring with "—" (read out as this), never another period's number.
  final String? missing;
  final bool showRemaining;
  final DateTime now;
  final Duration fillDelay;
  final double size;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final snap = snapshot;
    final picked = snap == null ? null : selectRings(snap.windows).outer;
    // One id for whatever window the ring shows, so switching between
    // 5시간 and 주간 moves the ring from the old value to the new one.
    final outer = picked == null
        ? null
        : UsageWindow(
            id: 'ring',
            label: picked.label,
            duration: picked.duration,
            usedPercent: picked.usedPercent,
            resetAt: picked.resetAt,
          );
    final empty = snap == null || missing != null;
    final stale = snap != null && showsStale(snap, now);
    final copy = snap == null ? null : statusCopy(snap, now);
    final balance = snap?.balances.firstOrNull;

    final Widget slot;
    // Also while a balance loads: never a ring for it.
    if (balance != null || snap == null && isBalanceProvider(provider)) {
      // A prepaid balance: the amount in a rounded tile, never a ring.
      slot = Container(
        width: size,
        height: size,
        padding: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: snap?.balanceAvailable == false
                ? TokColors.accent
                : palette.divider,
            width: 2,
          ),
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              balance == null ? '—' : compactBalance(balance),
              maxLines: 1,
              style: _valueStyle(
                stale || balance == null ? palette.mutedText : palette.text,
              ),
            ),
          ),
        ),
      );
    } else if (snap != null && outer == null && missing == null) {
      slot = Icon(copy!.icon, size: 20, color: palette.mutedText);
    } else {
      slot = Stack(
        alignment: Alignment.center,
        children: [
          UsageRing(
            selection: RingSelection(outer: outer),
            stale: stale,
            loading: empty,
            emptyLabel: missing,
            showRemaining: showRemaining,
            size: size,
            stroke: empty ? 2 : 4.5,
            showCenter: false,
          ),
          // One line inside the ring at any text size: shrunk, not wrapped.
          SizedBox(
            width: size - 10,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: outer == null
                  ? Text('—', style: _valueStyle(palette.mutedText))
                  : UsagePercent(
                      outer.id,
                      style: _valueStyle(
                        stale ? palette.mutedText : palette.text,
                      ),
                    ),
            ),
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
              key: const ValueKey('ring-circle'),
              dimension: size,
              child: Center(child: slot),
            ),
            const SizedBox(height: 2),
            // Shrinks in a narrow (four service) slot and at large text:
            // a fixed line, so the circles stay on the centre line under
            // the 5시간 / 주간 label.
            SizedBox(
              height: WidgetLayout.labelBelow - 2,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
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
                    if (copy != null && (outer != null || balance != null))
                      Padding(
                        padding: const EdgeInsets.only(left: 2),
                        child: Icon(
                          copy.icon,
                          size: 12,
                          color: palette.mutedText,
                        ),
                      ),
                  ],
                ),
              ),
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
