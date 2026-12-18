import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../shared/mori_sprites.dart';
import '../shared/provider_card.dart';
import '../shared/provider_meta.dart';
import '../shared/theme.dart';

/// "방금 갱신", "3분 전 갱신", "2시간 전 갱신", "1일 전 갱신".
String updatedAgoText(DateTime fetchedAt, DateTime now) {
  final ago = now.difference(fetchedAt);
  if (ago < const Duration(minutes: 1)) return '방금 갱신';
  if (ago < const Duration(hours: 1)) return '${ago.inMinutes}분 전 갱신';
  if (ago < const Duration(days: 1)) return '${ago.inHours}시간 전 갱신';
  return '${ago.inDays}일 전 갱신';
}

/// Newest `fetchedAt` among snapshots that are currently fresh.
DateTime? lastUpdated(Iterable<ProviderSnapshot> snaps) {
  DateTime? best;
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok) continue;
    if (best == null || s.fetchedAt.isAfter(best)) best = s.fetchedAt;
  }
  return best;
}

class DashboardPage extends ConsumerStatefulWidget {
  const DashboardPage({
    super.key,
    this.onOpenSettings,
    this.providers = ProviderId.values,
    this.showRemaining = false,
    this.bottom,
    this.banner,
  });

  final VoidCallback? onOpenSettings;

  /// Providers to show, in order.
  final List<ProviderId> providers;
  final bool showRemaining;

  /// Content of the bottom strip's left side (Mori lives here).
  final Widget? bottom;

  /// Shown under the header (update notice).
  final Widget? banner;

  @override
  ConsumerState<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends ConsumerState<DashboardPage> {
  Timer? _tick;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    // Keeps "N분 전 갱신" and the countdowns current.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await ref.read(pollerProvider).refreshNow();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final now = ref.watch(clockProvider)().toUtc();
    final snaps = ref.watch(snapshotsProvider).value ?? const {};
    final updated = lastUpdated(snaps.values);

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(
              refreshing: _refreshing,
              onRefresh: _refresh,
              onOpenSettings: widget.onOpenSettings,
            ),
            ?widget.banner,
            Expanded(
              child: _Cards(
                providers: widget.providers,
                snapshots: snaps,
                showRemaining: widget.showRemaining,
                now: now,
              ),
            ),
            SizedBox(
              height: 84,
              child: Stack(
                children: [
                  if (widget.bottom != null)
                    Positioned.fill(child: widget.bottom!),
                  Positioned(
                    right: 24,
                    bottom: 14,
                    child: Text(
                      updated == null
                          ? '갱신 대기 중'
                          : updatedAgoText(updated, now),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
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

class _Header extends StatelessWidget {
  const _Header({
    required this.refreshing,
    required this.onRefresh,
    required this.onOpenSettings,
  });

  final bool refreshing;
  final VoidCallback onRefresh;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 16, 6),
      child: Row(
        children: [
          Image.asset(
            MoriSprites.idle(MoriStage.calm),
            width: 40,
            height: 40,
            filterQuality: FilterQuality.none,
            isAntiAlias: false,
            errorBuilder: (_, _, _) => const SizedBox(width: 40),
          ),
          const SizedBox(width: 8),
          Text(
            '토큰모리',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w900,
              color: palette.text,
              letterSpacing: -0.5,
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: '새로고침',
            onPressed: refreshing ? null : onRefresh,
            icon: refreshing
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  )
                : Icon(Icons.refresh_rounded, color: palette.text),
          ),
          if (onOpenSettings != null)
            IconButton(
              tooltip: '설정',
              onPressed: onOpenSettings,
              icon: Icon(Icons.settings_outlined, color: palette.text),
            ),
        ],
      ),
    );
  }
}

class _Cards extends StatelessWidget {
  const _Cards({
    required this.providers,
    required this.snapshots,
    required this.showRemaining,
    required this.now,
  });

  final List<ProviderId> providers;
  final Map<ProviderId, ProviderSnapshot> snapshots;
  final bool showRemaining;
  final DateTime now;

  static const _gap = 14.0;
  static const _pad = 20.0;

  Widget _card(ProviderId id, double width) {
    final snap = snapshots[id];
    final ring = math.max(72.0, math.min(140.0, width * 0.55));
    if (snap == null) return _LoadingCard(provider: id, ringSize: ring);
    return ProviderCard(
      snapshot: snap,
      showRemaining: showRemaining,
      now: now,
      ringSize: ring,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (providers.isEmpty) {
      return Center(
        child: Text(
          '표시할 서비스가 없어요. 설정에서 켜 주세요.',
          style: TextStyle(color: TokPalette.of(context).mutedText),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, c) {
        final inner = c.maxWidth - _pad * 2;
        if (c.maxWidth >= 720) {
          final n = providers.length;
          final w = (inner - _gap * (n - 1)) / n;
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(_pad, 8, _pad, 4),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < n; i++) ...[
                    if (i > 0) const SizedBox(width: _gap),
                    Expanded(child: _card(providers[i], w)),
                  ],
                ],
              ),
            ),
          );
        }
        final cols = c.maxWidth >= 480 ? 2 : 1;
        final w = (inner - _gap * (cols - 1)) / cols;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(_pad, 8, _pad, 4),
          child: Wrap(
            spacing: _gap,
            runSpacing: _gap,
            children: [
              for (final id in providers)
                SizedBox(width: w, child: _card(id, w)),
            ],
          ),
        );
      },
    );
  }
}

class _LoadingCard extends StatelessWidget {
  const _LoadingCard({required this.provider, required this.ringSize});

  final ProviderId provider;
  final double ringSize;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(providerIcon(provider), color: TokColors.accent, size: 22),
                const SizedBox(width: 8),
                Text(
                  providerName(provider),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: ringSize,
              child: Center(
                child: Text(
                  '불러오는 중…',
                  style: TextStyle(color: palette.mutedText),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
