import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/provider_meta.dart';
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
  double textScale = 1,
  Map<ProviderId, ProviderSnapshot>? snapshots,
  bool mori = false,
  bool showRemaining = false,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  t.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  final snaps = {
    for (final e in (snapshots ?? allSnaps()).entries)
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
          showRemaining: showRemaining,
          bannerShown: banner,
          banner: banner ? const SizedBox(height: 56) : null,
          // Stands in for Mori's strip (its height is what matters).
          bottom: mori ? (h) => SizedBox(height: h) : null,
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
        testWidgets('dashboard $size with $n cards, banner $banner', (t) async {
          final providers = limitProviderIds.take(n).toList();
          await pumpDashboard(t, size, providers, banner: banner);
          expect(t.takeException(), isNull, reason: 'no overflow');
          final cards = find.byType(ProviderCard);
          expect(cards, findsNWidgets(n));
          final rects = [for (var i = 0; i < n; i++) t.getRect(cards.at(i))];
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

  // The worst a card meets at once: large text, 100 % (or "남음"), a long
  // error with the retry button, a cached card, the update banner and
  // Mori's strip.
  final hard = {
    ProviderId.claude: claudeSnap(
      fiveHour: 100,
      status: SnapshotStatus.error,
      message: '사용량을 불러오지 못했어요. 네트워크 연결이나 로그인 상태를 확인해 주세요',
    ),
    ProviderId.codex: codexSnap(fiveHour: 100, week: 100),
    ProviderId.antigravity: agySnap(week: 100),
  };
  for (final scale in [1.5, 2.0]) {
    for (final size in const [
      Size(640, 420),
      Size(900, 560),
      Size(1600, 900),
    ]) {
      for (final remaining in [false, true]) {
        testWidgets('text ${scale}x at $size, remaining $remaining: no '
            'overflow', (t) async {
          await pumpDashboard(
            t,
            size,
            limitProviderIds,
            banner: true,
            mori: true,
            textScale: scale,
            snapshots: hard,
            showRemaining: remaining,
          );
          expect(t.takeException(), isNull, reason: 'no overflow');
          expect(find.byTooltip('다시 시도'), findsOneWidget);
          // Ring centres stay inside their rings.
          for (final e in find.byType(UsageRing).evaluate()) {
            final ring = t.getRect(find.byWidget(e.widget));
            final texts = find.descendant(
              of: find.byWidget(e.widget),
              matching: find.byType(Text),
            );
            for (final x in texts.evaluate()) {
              final r = t.getRect(find.byWidget(x.widget));
              expect(ring.inflate(0.5).contains(r.topLeft), isTrue);
              expect(ring.inflate(0.5).contains(r.bottomRight), isTrue);
            }
          }
        });
      }
    }
  }

  testWidgets('the header icon is decoded at its drawn size, not 1024 px', (
    t,
  ) async {
    await pumpDashboard(t, const Size(900, 560), limitProviderIds);
    final img = t.widget<Image>(
      find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is ResizeImage &&
            (w.image as ResizeImage).imageProvider is AssetImage &&
            ((w.image as ResizeImage).imageProvider as AssetImage).assetName ==
                appIconAsset,
      ),
    );
    final r = img.image as ResizeImage;
    expect((r.width, r.height), (32, 32));
  });

  testWidgets('a very large window: cards capped in height and centred', (
    t,
  ) async {
    const size = Size(2560, 1440);
    await pumpDashboard(t, size, limitProviderIds);
    final cards = find.byType(ProviderCard);
    final card = t.getRect(cards.first);
    final ring = t.getSize(find.byType(UsageRing).first).width;
    expect(ring, 280);
    // About the ring and its legend, not the whole window height.
    // Claude has one extra model row.
    expect(
      card.height,
      lessThanOrEqualTo(cardHeightCap(ring: ring, extras: 1) + 0.5),
    );
    expect(card.height, lessThan(size.height * 0.5));
    // Centred in the space between the header and the bottom strip.
    final area = t.getRect(find.byType(SingleChildScrollView));
    expect(card.center.dy, closeTo(area.center.dy, 1));
    // The default window keeps its full-height cards.
    await pumpDashboard(t, const Size(900, 560), limitProviderIds);
    final small = t.getRect(find.byType(ProviderCard).first);
    final smallArea = t.getRect(find.byType(SingleChildScrollView));
    expect(small.height, closeTo(smallArea.height - 16, 0.5));
  });

  testWidgets('resizing snaps the rings: no fill animation runs again', (
    t,
  ) async {
    await pumpDashboard(t, const Size(900, 560), limitProviderIds);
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
