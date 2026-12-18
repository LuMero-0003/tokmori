import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/dashboard_page.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Future<void> pumpDashboard(
  WidgetTester t,
  Size size,
  List<ProviderId> providers, {
  bool banner = false,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final snaps = {
    for (final e in allSnaps().entries)
      if (providers.contains(e.key)) e.key: e.value,
  };
  final poller = UsagePoller(
    collectors: [for (final s in snaps.values) FakeCollector(s)],
    initial: snaps,
  );
  addTearDown(poller.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        pollerProvider.overrideWithValue(poller),
        snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
        clockProvider.overrideWithValue(() => fixedNow),
      ],
      child: MaterialApp(
        theme: tokTheme(Brightness.light),
        home: DashboardPage(
          providers: providers,
          bannerShown: banner,
          banner: banner ? const SizedBox(height: 56) : null,
        ),
      ),
    ),
  );
  await t.pump(const Duration(seconds: 2));
}

void main() {
  test('ring size grows with the window, capped by the card', () {
    double at(Size w, {double? card, int extras = 0}) {
      final cols = cardColumns(w.width, 3);
      final cardW = card ?? (w.width - 40 - 12 * (cols - 1)) / cols;
      return cardRingSize(
        cardWidth: cardW,
        minHeight: w.height - 64 - 88 - 16,
        extras: extras,
        window: w,
      );
    }

    // The 900x560 default keeps today's size.
    expect(at(const Size(900, 560)), 180);
    expect(at(const Size(1200, 720)), inInclusiveRange(220, 240));
    expect(at(const Size(1600, 900)), inInclusiveRange(260, 280));
    expect(at(const Size(2560, 1440)), 280);
    // A narrow card or a short window still limits it.
    expect(at(const Size(1600, 900), card: 200), 168);
    expect(
      at(const Size(1600, 620), extras: 1),
      lessThan(at(const Size(1600, 900), extras: 1)),
    );
  });

  test('the centre number scales with the ring', () {
    expect(ringNumberSize(120), 22);
    expect(ringNumberSize(180), 32);
    expect(ringNumberSize(230), inInclusiveRange(38, 42));
    expect(ringNumberSize(280), inInclusiveRange(44, 48));
  });

  const sizes = [
    Size(640, 420),
    Size(900, 560),
    Size(1200, 720),
    Size(1600, 900),
    Size(2560, 1440),
  ];
  for (final size in sizes) {
    for (final n in [1, 2, 3]) {
      for (final banner in [false, true]) {
        testWidgets('dashboard $size with $n cards, banner $banner', (
          t,
        ) async {
          final providers = ProviderId.values.take(n).toList();
          await pumpDashboard(t, size, providers, banner: banner);
          expect(t.takeException(), isNull, reason: 'no overflow');
          final cards = find.byType(ProviderCard);
          expect(cards, findsNWidgets(n));
          final rects = [
            for (var i = 0; i < n; i++) t.getRect(cards.at(i)),
          ];
          for (final r in rects) {
            expect(r.width, lessThanOrEqualTo(maxCardWidth + 0.5));
            expect(r.left, greaterThanOrEqualTo(0));
            expect(r.right, lessThanOrEqualTo(size.width));
          }
          // Fewer cards than columns: centred, not stretched.
          if (n <= cardColumns(size.width, n)) {
            final mid = (rects.first.left + rects.last.right) / 2;
            expect(mid, closeTo(size.width / 2, 1), reason: 'centred');
          }
          final ring = t.getSize(find.byType(UsageRing).first);
          expect(ring.width, greaterThanOrEqualTo(72));
          expect(ring.width, lessThanOrEqualTo(280));
        });
      }
    }
  }

  testWidgets('resizing snaps the rings: no fill animation runs again', (
    t,
  ) async {
    await pumpDashboard(t, const Size(900, 560), ProviderId.values);
    await t.pump(const Duration(seconds: 2));
    final small = t.getSize(find.byType(UsageRing).first).width;
    t.view.physicalSize = const Size(1600, 900);
    await t.pump();
    expect(t.getSize(find.byType(UsageRing).first).width, greaterThan(small));
    // Nothing animates after the resize frame.
    await t.pump(const Duration(milliseconds: 16));
    expect(t.binding.hasScheduledFrame, isFalse);
  });
}
