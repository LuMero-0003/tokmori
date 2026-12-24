import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/settings.dart' show WidgetPeriod;
import 'package:tokmori/shared/refresh_glyph.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori/shared/widget_reset.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Future<void> pumpWidgetPage(
  WidgetTester t,
  Map<ProviderId, ProviderSnapshot> snaps, {
  List<ProviderId> providers = limitProviderIds,
  Size size = const Size(320, 120),
  ValueChanged<ProviderId>? onRingTap,
  VoidCallback? onResetTap,
  VoidCallback? onDoubleTap,
  Widget? mori,
  VoidCallback? onDragStart,
  double textScale = 1,
  double dpr = 1,
  WidgetPeriod period = WidgetPeriod.fiveHour,
}) async {
  t.view.physicalSize = size * dpr;
  t.view.devicePixelRatio = dpr;
  addTearDown(t.view.reset);
  t.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
        clockProvider.overrideWithValue(() => fixedNow),
      ],
      child: MaterialApp(
        theme: tokTheme(Brightness.light),
        home: WidgetPage(
          providers: providers,
          period: period,
          onRingTap: onRingTap,
          onResetTap: onResetTap,
          onDoubleTap: onDoubleTap,
          onDragStart: onDragStart ?? () {},
          mori: mori,
        ),
      ),
    ),
  );
  await t.pump();
  // Let the first fill finish.
  await t.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('a resized widget tells its content the physical pixels per '
      'layout pixel, so Mori stays on whole pixels', (t) async {
    final seen = <double>[];
    final probe = Builder(
      builder: (context) {
        seen.add(MediaQuery.devicePixelRatioOf(context));
        return const SizedBox.square(dimension: 56);
      },
    );
    // 400x150 logical at 150 %: 1.25 x the 320x120 layout.
    await pumpWidgetPage(
      t,
      allSnaps(),
      size: const Size(400, 150),
      dpr: 1.5,
      mori: probe,
    );
    expect(seen.last, closeTo(1.875, 1e-9));
    expect(scaledPixelRatio(1.5, 1000, 320), closeTo(4.6875, 1e-9));
    expect(scaledPixelRatio(2, 320, 320), 2);
    expect(scaledPixelRatio(1.5, double.infinity, 320), 1.5);
  });

  testWidgets('shows initials, percents and the soonest hot countdown', (
    t,
  ) async {
    await pumpWidgetPage(t, allSnaps());
    expect(find.text('C'), findsOneWidget);
    expect(find.text('X'), findsOneWidget);
    expect(find.text('G'), findsOneWidget);
    expect(find.text('42%'), findsOneWidget);
    expect(find.text('87%'), findsOneWidget);
    // The 5시간 view: Antigravity has a weekly limit only.
    expect(find.text('20%'), findsNothing);
    expect(find.text('—'), findsOneWidget);
    // The reset clock shows the time only, and whose reset it is.
    expect(find.text('리셋'), findsNothing);
    expect(find.text('35분'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
  });

  testWidgets('a disabled provider is absent', (t) async {
    await pumpWidgetPage(
      t,
      allSnaps(),
      providers: const [ProviderId.claude, ProviderId.antigravity],
    );
    expect(find.text('X'), findsNothing);
    expect(find.text('87%'), findsNothing);
    // Without Codex no 5-hour window is at 50 %+: the soonest one.
    expect(find.text('2시간 10분'), findsOneWidget);
  });

  group('clicks', () {
    late List<ProviderId> rings;
    late int resets, doubles, drags;
    Future<void> pump(WidgetTester t) async {
      rings = [];
      resets = doubles = drags = 0;
      await pumpWidgetPage(
        t,
        allSnaps(),
        onRingTap: rings.add,
        onResetTap: () => resets++,
        onDoubleTap: () => doubles++,
        onDragStart: () => drags++,
      );
    }

    Future<void> quick(WidgetTester t, Finder a, Finder b) async {
      await t.tap(a);
      await t.pump(const Duration(milliseconds: 150));
      await t.tap(b);
      await t.pump(const Duration(milliseconds: 500));
    }

    testWidgets('two different rings quickly: two clicks', (t) async {
      await pump(t);
      await quick(t, find.text('C'), find.text('X'));
      expect(rings, [ProviderId.claude, ProviderId.codex]);
      expect(doubles, 0);
    });

    testWidgets('a ring then the clock quickly: two clicks', (t) async {
      await pump(t);
      await quick(t, find.text('G'), find.text('35분'));
      expect(rings, [ProviderId.antigravity]);
      expect(resets, 1);
      expect(doubles, 0);
    });

    testWidgets('the same ring twice: the dashboard, no ring click', (t) async {
      await pump(t);
      await quick(t, find.text('C'), find.text('C'));
      expect(doubles, 1);
      expect(rings, isEmpty);
    });

    testWidgets('a double click on the background opens the dashboard', (
      t,
    ) async {
      await pump(t);
      final card = t.getRect(find.byType(WidgetPage));
      final empty = Offset(card.center.dx, card.top + 10);
      await t.tapAt(empty);
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(empty);
      await t.pump(const Duration(milliseconds: 500));
      expect(doubles, 1);
    });

    testWidgets('dragging from a ring or the background moves the widget', (
      t,
    ) async {
      await pump(t);
      await t.drag(find.text('X'), const Offset(40, 0));
      await t.pump(const Duration(milliseconds: 400));
      final card = t.getRect(find.byType(WidgetPage));
      await t.dragFrom(
        Offset(card.center.dx, card.top + 10),
        const Offset(30, 5),
      );
      await t.pump(const Duration(milliseconds: 400));
      expect(drags, 2);
      expect(rings, isEmpty);
    });
  });

  testWidgets('rings and the clock are clickable; circles on the centre '
      'line', (t) async {
    final rings = <ProviderId>[];
    var resets = 0;
    var doubles = 0;
    await pumpWidgetPage(
      t,
      allSnaps(),
      onRingTap: rings.add,
      onResetTap: () => resets++,
      onDoubleTap: () => doubles++,
    );
    await t.tap(find.text('X'));
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('35분'));
    await t.pump(const Duration(milliseconds: 400));
    expect(rings, [ProviderId.codex]);
    expect(resets, 1);
    // A double click opens the dashboard and is not a ring click.
    await t.tap(find.text('C'));
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(find.text('C'));
    await t.pump(const Duration(milliseconds: 400));
    expect(doubles, 1);
    expect(rings, [ProviderId.codex]);
    // A drag is not a click either.
    await t.drag(find.text('G'), const Offset(40, 0));
    await t.pump(const Duration(milliseconds: 400));
    expect(rings, [ProviderId.codex]);

    // Vertical centre of the window: 60.
    for (final id in limitProviderIds) {
      final ring = find.descendant(
        of: find.byKey(ValueKey(id)),
        matching: find.byType(UsageRing),
      );
      expect(t.getCenter(ring).dy, closeTo(60, 0.5), reason: '$id');
    }
    expect(t.getCenter(find.byType(RefreshGlyph)).dy, closeTo(60, 0.5));
  });

  for (final size in [
    const Size(320, 120),
    const Size(240, 90),
    const Size(640, 240),
  ]) {
    testWidgets('layout at $size: Mori left, rings centred, clock right', (
      t,
    ) async {
      await pumpWidgetPage(
        t,
        allSnaps(),
        size: size,
        mori: const ColoredBox(key: ValueKey('mori'), color: Color(0xFF000000)),
      );
      expect(t.takeException(), isNull, reason: 'no overflow');
      final w = size.width;
      final mid = size.height / 2;
      final rings = t.getRect(find.byKey(const ValueKey('widget-rings')));
      final mori = t.getRect(find.byKey(const ValueKey('mori')));
      final clock = t.getRect(find.byKey(const ValueKey('widget-reset')));
      expect(rings.center.dx, closeTo(w / 2, 0.5));
      expect(mori.center.dy, closeTo(mid, 0.5));
      expect(mori.left, lessThan(w * 0.1));
      expect(clock.right, greaterThan(w * 0.9));
      expect(mori.right, lessThanOrEqualTo(rings.left));
      expect(rings.right, lessThanOrEqualTo(clock.left));
      expect(t.getCenter(find.byType(RefreshGlyph)).dy, closeTo(mid, 0.5));
      for (final text in ['35분', 'Codex']) {
        final r = t.getRect(find.text(text));
        expect(r.left, greaterThanOrEqualTo(clock.left - 0.5), reason: text);
        expect(r.right, lessThanOrEqualTo(clock.right + 0.5), reason: text);
        expect(r.bottom, lessThan(size.height), reason: text);
      }
      // Top to bottom: the agent's name, the clock, the time.
      final icon = t.getRect(find.byType(RefreshGlyph));
      final name = t.getRect(find.text('Codex'));
      final time = t.getRect(find.text('35분'));
      expect(name.bottom, lessThanOrEqualTo(icon.top + 0.5));
      expect(time.top, greaterThanOrEqualTo(icon.bottom - 0.5));
      // At least 10 px (at 320x120, scaled with the widget) between the
      // time and the card's bottom edge (the card sits 4 px inside).
      final scale = size.height / 120;
      final cardBottom = size.height - 4 * scale;
      expect(cardBottom - time.bottom, greaterThanOrEqualTo(10 * scale));
      expect(name.top - 4 * scale, greaterThanOrEqualTo(10 * scale));
    });
  }

  testWidgets('a long countdown and provider name still fit', (t) async {
    final now = fixedNow;
    final snaps = {
      ProviderId.antigravity: ProviderSnapshot(
        provider: ProviderId.antigravity,
        windows: [
          UsageWindow(
            id: 'weekly',
            label: '주간',
            usedPercent: 90,
            resetAt: now.add(const Duration(days: 6, hours: 23, minutes: 59)),
          ),
        ],
        fetchedAt: now,
        status: SnapshotStatus.ok,
      ),
    };
    await pumpWidgetPage(
      t,
      snaps,
      providers: const [ProviderId.antigravity],
      size: const Size(240, 90),
      period: WidgetPeriod.weekly,
    );
    expect(t.takeException(), isNull);
    final clock = t.getRect(find.byKey(const ValueKey('widget-reset')));
    final name = t.getRect(find.text('Gemini'));
    expect(name.left, greaterThanOrEqualTo(clock.left - 0.5));
    expect(name.right, lessThanOrEqualTo(clock.right + 0.5));
  });

  for (final scale in [1.5, 2.0]) {
    for (final size in const [Size(320, 120), Size(240, 90)]) {
      testWidgets('text at ${scale}x, $size: numbers stay in their rings', (
        t,
      ) async {
        final full = {
          ProviderId.claude: claudeSnap(fiveHour: 100, week: 100),
          ProviderId.codex: codexSnap(fiveHour: 100, week: 100),
          ProviderId.antigravity: agySnap(week: 100),
        };
        await pumpWidgetPage(
          t,
          full,
          size: size,
          textScale: scale,
          period: WidgetPeriod.weekly,
        );
        expect(t.takeException(), isNull);
        // The 주간 label stays above the circles.
        final label = t.getRect(find.text('주간'));
        for (final r in find.byKey(const ValueKey('ring-circle')).evaluate()) {
          expect(
            label.bottom,
            lessThanOrEqualTo(t.getRect(find.byWidget(r.widget)).top + 0.01),
          );
        }
        final rings = find.byType(UsageRing);
        final numbers = find.text('100%');
        expect(numbers, findsNWidgets(3));
        for (var i = 0; i < 3; i++) {
          final ring = t.getRect(rings.at(i));
          final number = t.getRect(numbers.at(i));
          // One line, not wrapped into "100" and "%" ...
          final text = t.renderObject<RenderParagraph>(numbers.at(i));
          expect(
            text.size.width,
            greaterThanOrEqualTo(text.getMaxIntrinsicWidth(1e6) - 0.5),
          );
          expect(
            text.size.height,
            greaterThanOrEqualTo(text.getMinIntrinsicHeight(1e6) - 0.5),
          );
          // ... and drawn inside the ring.
          expect(ring.inflate(0.5).contains(number.topLeft), isTrue);
          expect(ring.inflate(0.5).contains(number.bottomRight), isTrue);
        }
        // The card itself still fits the window.
        final card = t.getRect(find.byType(WidgetPage));
        expect(card.bottom, lessThanOrEqualTo(size.height + 0.5));
      });
    }
  }

  testWidgets('a resized widget scales its content', (t) async {
    await pumpWidgetPage(t, allSnaps(), size: const Size(480, 180));
    expect(t.takeException(), isNull);
    final r = t.getRect(find.text('87%'));
    // Text at 1.5x: wider than the same text at 320x120.
    expect(r.height, greaterThan(14 * 1.4));
  });

  test('widgetCountdown falls back to the soonest overall', () {
    final snaps = [claudeSnap(fiveHour: 10, week: 20)];
    expect(widgetCountdown(snaps, fixedNow), '리셋 2시간 10분');
    expect(widgetCountdown(const [], fixedNow), '');
  });
}
