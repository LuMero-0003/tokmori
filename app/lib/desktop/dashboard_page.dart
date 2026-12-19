import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../shared/balance_strip.dart';
import '../shared/motion.dart';
import '../shared/provider_card.dart';
import '../shared/provider_meta.dart';
import '../shared/refresh_glyph.dart';
import '../shared/theme.dart';
import '../shared/tok_menu.dart';

export '../shared/provider_meta.dart' show updatedAgoText;

/// Newest `fetchedAt` among snapshots that are currently fresh.
DateTime? lastUpdated(Iterable<ProviderSnapshot> snaps) {
  DateTime? best;
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok) continue;
    if (best == null || s.fetchedAt.isAfter(best)) best = s.fetchedAt;
  }
  return best;
}

/// The bottom line: when the shown providers last succeeded. A failure
/// time never counts as a success.
String updatedLine(Iterable<ProviderSnapshot> snaps, DateTime now) {
  final ok = lastUpdated(snaps);
  if (ok != null) return updatedAgoText(ok, now);
  DateTime? cached;
  for (final s in snaps) {
    if (!s.hasValues) continue;
    if (cached == null || s.fetchedAt.isAfter(cached)) cached = s.fetchedAt;
  }
  if (cached == null) return '갱신 대기 중';
  final ago = updatedAgoText(cached, now);
  return ago == '방금 갱신' ? '마지막 성공 방금 전' : '마지막 성공 ${ago.replaceAll(' 갱신', '')}';
}

/// The program icon (pixel Mori), shown at the header's left.
const appIconAsset = 'assets/app/app_icon.png';

/// Small window layout (motion spec §7 P0): below 720 wide or 480 high.
bool isCompact(Size window) => window.width < 720 || window.height < 480;

/// Columns of cards for a window [width] and [count] cards.
int cardColumns(double width, int count) {
  final max = width >= 880
      ? 4
      : width >= 720
      ? 3
      : width >= 560
      ? 2
      : 1;
  final columns = math.min(max, count);
  // Four cards never leave one alone under a row of three: two by two.
  if (count == 4 && columns == 3) return 2;
  return math.max(1, columns);
}

class DashboardPage extends ConsumerWidget {
  const DashboardPage({
    super.key,
    this.onOpenSettings,
    this.onOpenStats,
    this.providers = limitProviderIds,
    this.showRemaining = false,
    this.bottom,
    this.banner,
    this.bannerShown = false,
    this.onCardTap,
    this.captionRightInset = 0,
    this.checking = false,
    this.notice,
  });

  final VoidCallback? onOpenSettings;

  /// The first-run connection check runs: a calm placeholder instead of
  /// cards (no flash of error cards).
  final bool checking;

  /// Shown under the banner (the DeepSeek offer).
  final Widget? notice;

  /// Opens the statistics page; null hides its button.
  final VoidCallback? onOpenStats;

  /// Click on a provider's card.
  final ValueChanged<ProviderId>? onCardTap;

  /// Room kept free at the header's right end for the window buttons
  /// (drawn over the page by the app, see `WindowCaptionButtons`).
  final double captionRightInset;

  /// Providers to show, in order.
  final List<ProviderId> providers;
  final bool showRemaining;

  /// Builds the bottom strip's left side (Mori) for a strip of the given
  /// height; null when Mori is off.
  final Widget Function(double height)? bottom;

  /// Shown under the header (update notice).
  final Widget? banner;

  /// Whether [banner] is (or is opening to be) visible. Ring sizes follow
  /// this final state, not the banner's height while it animates.
  final bool bannerShown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final size = MediaQuery.sizeOf(context);
    final compact = isCompact(size);
    final bottomHeight = bottom == null
        ? 44.0
        : compact
        ? 64.0
        : 88.0;

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(
              compact: compact,
              rightInset: captionRightInset,
              onOpenSettings: onOpenSettings,
              onOpenStats: onOpenStats,
              onRefresh: () => ref.read(refreshingProvider.notifier).run(),
            ),
            ?banner,
            ?notice,
            Expanded(
              child: checking
                  ? const _Checking()
                  : _Cards(
                      onOpenSettings: onOpenSettings,
                      onCardTap: onCardTap,
                      providers: providers,
                      showRemaining: showRemaining,
                      compact: compact,
                      // Final card height: window minus header, bottom strip,
                      // padding, the banner (48 + 8) when it is shown and
                      // the balance strips under the rings.
                      ringBasis:
                          size.height -
                          (compact ? 52 : 64) -
                          bottomHeight -
                          16 -
                          (bannerShown ? 56 : 0) -
                          (providers.any(isBalanceProvider)
                              ? balanceStripHeight + 12
                              : 0),
                    ),
            ),
            SizedBox(
              height: bottomHeight,
              child: Stack(
                children: [
                  if (bottom != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 4,
                      bottom: 4,
                      child: RepaintBoundary(child: bottom!(bottomHeight - 8)),
                    ),
                  Positioned(
                    right: 20,
                    top: 0,
                    bottom: 0,
                    child: Center(child: _UpdatedText(providers: providers)),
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

/// "3분 전 갱신": swaps at once as time passes; a fresh success shows in
/// the body colour and fades to the muted colour.
class _UpdatedText extends ConsumerWidget {
  const _UpdatedText({required this.providers});
  final List<ProviderId> providers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = TokPalette.of(context);
    final now = ref.watch(nowProvider).toUtc();
    final snaps = ref.watch(snapshotsProvider).value ?? const {};
    final shown = [
      for (final id in providers)
        if (snaps[id] != null) snaps[id]!,
    ];
    final ok = lastUpdated(shown);
    final style = TextStyle(
      fontSize: 16,
      height: 22 / 16,
      fontWeight: FontWeight.w700,
      color: palette.mutedText,
    );
    return TweenAnimationBuilder<Color?>(
      key: ValueKey(ok),
      tween: ColorTween(
        begin: ok == null ? palette.mutedText : palette.text,
        end: palette.mutedText,
      ),
      duration: Motion.of(context, Motion.base),
      curve: Motion.enter,
      builder: (context, color, _) =>
          Text(updatedLine(shown, now), style: style.copyWith(color: color)),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({
    required this.compact,
    required this.rightInset,
    required this.onRefresh,
    required this.onOpenSettings,
    required this.onOpenStats,
  });

  final bool compact;
  final double rightInset;
  final VoidCallback onRefresh;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenStats;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = TokPalette.of(context);
    final busy = ref.watch(refreshingProvider);
    final pad = compact ? 16.0 : 20.0;
    final iconPx =
        ((compact ? 28 : 32) * MediaQuery.devicePixelRatioOf(context)).round();
    return SizedBox(
      height: compact ? 52 : 64,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          pad,
          0,
          rightInset > 0 ? rightInset : pad - 8,
          0,
        ),
        child: Row(
          children: [
            Image.asset(
              appIconAsset,
              width: compact ? 28 : 32,
              height: compact ? 28 : 32,
              // Decoded at the drawn size, not the 1024 px file.
              cacheWidth: iconPx,
              cacheHeight: iconPx,
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, _, _) => SizedBox(width: compact ? 28 : 32),
            ),
            const SizedBox(width: 8),
            Text(
              '토큰모리',
              style: TextStyle(
                fontSize: compact ? 22 : 26,
                height: compact ? 28 / 22 : 32 / 26,
                fontWeight: FontWeight.w800,
                color: palette.text,
              ),
            ),
            const Spacer(),
            if (onOpenStats != null)
              IconButton(
                tooltip: '통계',
                onPressed: onOpenStats,
                icon: Icon(Icons.insights_rounded, color: palette.text),
              ),
            IconButton(
              tooltip: busy ? '갱신 중' : '새로고침 (F5)',
              onPressed: onRefresh,
              icon: RefreshGlyph(
                busy: busy,
                color: palette.text,
                confirm: true,
              ),
            ),
            if (onOpenSettings != null)
              IconButton(
                tooltip: '설정 (Ctrl+,)',
                onPressed: onOpenSettings,
                icon: Icon(Icons.settings_outlined, color: palette.text),
              ),
          ],
        ),
      ),
    );
  }
}

/// "서비스를 확인하고 있어요" while the first-run check runs.
class _Checking extends StatelessWidget {
  const _Checking();

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: palette.mutedText,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '서비스를 확인하고 있어요',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: palette.mutedText,
            ),
          ),
        ],
      ),
    );
  }
}

class _Cards extends ConsumerStatefulWidget {
  const _Cards({
    this.onOpenSettings,
    this.onCardTap,
    required this.providers,
    required this.showRemaining,
    required this.compact,
    required this.ringBasis,
  });

  final List<ProviderId> providers;
  final bool showRemaining;
  final bool compact;
  final double ringBasis;
  final ValueChanged<ProviderId>? onCardTap;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<_Cards> createState() => _CardsState();
}

class _CardsState extends ConsumerState<_Cards> {
  final _scroll = ScrollController();

  static const _gap = 12.0;
  static const _vpad = 8.0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _refreshOne(ProviderId id) =>
      unawaited(ref.read(providerRefreshingProvider.notifier).run(id));

  /// Right-click on a card: refresh only that provider.
  Future<void> _cardMenu(ProviderId id, Offset at) async {
    final choice = await showTokMenu<String>(
      context: context,
      position: at,
      items: [
        TokMenuItem(
          value: 'refresh',
          label: '${providerName(id)} 새로고침',
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    );
    if (choice == 'refresh' && mounted) _refreshOne(id);
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final providers = widget.providers;
    if (providers.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '연결된 서비스가 없어요',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '설정에서 서비스를 켜 주세요',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: palette.mutedText,
              ),
            ),
            if (widget.onOpenSettings != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: widget.onOpenSettings,
                child: const Text('설정 열기'),
              ),
            ],
          ],
        ),
      );
    }
    final now = ref.watch(nowProvider).toUtc();
    final snaps = ref.watch(snapshotsProvider).value ?? const {};
    final allBusy = ref.watch(refreshingProvider);
    final busy = ref.watch(providerRefreshingProvider);
    final outcome = ref.watch(refreshOutcomeProvider);
    final compact = widget.compact;
    final pad = compact ? 16.0 : 20.0;
    // Balance providers (no ring) go to low strips under the ring cards.
    final ringIds = [
      for (final id in providers)
        if (!isBalanceProvider(id)) id,
    ];
    final balanceIds = [
      for (final id in providers)
        if (isBalanceProvider(id)) id,
    ];

    Widget strips(double width) {
      final cols = balanceStripColumns(width, balanceIds.length, gap: _gap);
      final w = (width - _gap * (cols - 1)) / cols;
      return Wrap(
        spacing: _gap,
        runSpacing: 8,
        children: [
          for (final id in balanceIds)
            SizedBox(
              width: w,
              child: BalanceStrip(
                key: ValueKey(id),
                provider: id,
                snapshot: snaps[id],
                now: now,
                compact: compact,
                onTap: widget.onCardTap == null
                    ? null
                    : () => widget.onCardTap!(id),
                onRefresh: () => _refreshOne(id),
                refreshing: allBusy || busy.contains(id),
                onSecondaryTap: (at) => _cardMenu(id, at),
              ),
            ),
        ],
      );
    }

    if (ringIds.isEmpty) {
      // Only balances: the strips, centred, with a pointer to the rest.
      final palette = TokPalette.of(context);
      return LayoutBuilder(
        builder: (context, c) => SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(pad, _vpad, pad, _vpad),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0, c.maxHeight - _vpad * 2),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LayoutBuilder(builder: (context, c) => strips(c.maxWidth)),
                    const SizedBox(height: 12),
                    Text(
                      '사용량 한도가 있는 서비스는 설정에서 켤 수 있어요',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: palette.mutedText,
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

    final rings = LayoutBuilder(
      builder: (context, c) {
        final providers = ringIds;
        final n = providers.length;
        final cols = cardColumns(MediaQuery.sizeOf(context).width, n);
        final cardW = math.min(
          maxCardWidth,
          (c.maxWidth - pad * 2 - _gap * (cols - 1)) / cols,
        );
        final window = MediaQuery.sizeOf(context);
        final viewport = math.max(0.0, c.maxHeight - _vpad * 2);

        final rows = <Widget>[];
        for (var start = 0; start < n; start += cols) {
          final ids = providers.sublist(start, math.min(n, start + cols));
          final extras = ids
              .map((id) => selectRings(snaps[id]?.windows ?? const []).extras)
              .fold(0, (m, e) => math.max(m, e.length));
          final ring = compact
              ? 120.0
              : cardRingSize(
                  cardWidth: cardW,
                  minHeight: widget.ringBasis,
                  // With balance strips (and the update banner) the rings
                  // may get smaller so nothing has to scroll at 900x560.
                  minRing: balanceIds.isEmpty ? 140 : 72,
                  extras: extras,
                  window: window,
                );
          // Every card is as tall as the viewport allows, up to about its
          // content on a very large window (then the rows sit centred).
          final minHeight = compact
              ? 0.0
              : math.min(viewport, cardHeightCap(ring: ring, extras: extras));
          if (rows.isNotEmpty) rows.add(const SizedBox(height: _gap));
          rows.add(
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: IntrinsicHeight(
                child: Row(
                  // Fewer or narrower cards than the width: centred.
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < ids.length; i++) ...[
                      if (i > 0) const SizedBox(width: _gap),
                      SizedBox(
                        width: cardW,
                        child: ProviderCard(
                          key: ValueKey(ids[i]),
                          onTap: widget.onCardTap == null
                              ? null
                              : () => widget.onCardTap!(ids[i]),
                          provider: ids[i],
                          snapshot: snaps[ids[i]],
                          showRemaining: widget.showRemaining,
                          now: now,
                          ringSize: ring,
                          compact: compact,
                          fillDelay: Motion.step * (start + i),
                          legendHeight: legendHeightFor(
                            extras,
                            cardWidth: cardW,
                          ),
                          showExperimental: cardW >= narrowCardWidth,
                          refreshing: allBusy || busy.contains(ids[i]),
                          failPulse:
                              outcome != null && outcome.failed.contains(ids[i])
                              ? outcome.seq
                              : null,
                          onRefresh: () => _refreshOne(ids[i]),
                          onSecondaryTap: (at) => _cardMenu(ids[i], at),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }

        return Scrollbar(
          controller: _scroll,
          thumbVisibility: compact,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(pad, _vpad, pad, _vpad),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: viewport),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              ),
            ),
          ),
        );
      },
    );
    if (balanceIds.isEmpty) return rings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: rings),
        Padding(
          // With the ring area's own bottom padding: the card gap (12).
          padding: EdgeInsets.fromLTRB(pad, _gap - _vpad, pad, _vpad),
          child: LayoutBuilder(
            builder: (context, c) {
              // As wide as the row of ring cards above it.
              final cols = cardColumns(
                MediaQuery.sizeOf(context).width,
                ringIds.length,
              );
              final cardW = math.min(
                maxCardWidth,
                (c.maxWidth - _gap * (cols - 1)) / cols,
              );
              final w = math.min(c.maxWidth, cardW * cols + _gap * (cols - 1));
              return Center(
                child: SizedBox(width: w, child: strips(w)),
              );
            },
          ),
        ),
      ],
    );
  }
}
