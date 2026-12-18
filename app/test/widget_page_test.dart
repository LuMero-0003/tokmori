import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/shared/refresh_glyph.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Future<void> pumpWidgetPage(
  WidgetTester t,
  Map<ProviderId, ProviderSnapshot> snaps, {
  List<ProviderId> providers = ProviderId.values,
  Size size = const Size(320, 120),
  ValueChanged<ProviderId>? onRingTap,
  VoidCallback? onResetTap,
  VoidCallback? onDoubleTap,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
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
          onRingTap: onRingTap,
          onResetTap: onResetTap,
          onDoubleTap: onDoubleTap,
          onDragStart: () {},
        ),
      ),
    ),
  );
  await t.pump();
  // Let the first fill finish.
  await t.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('shows initials, percents and the soonest hot countdown', (
    t,
  ) async {
    await pumpWidgetPage(t, allSnaps());
    expect(find.text('C'), findsOneWidget);
    expect(find.text('X'), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
    expect(find.text('42%'), findsOneWidget);
    expect(find.text('87%'), findsOneWidget);
    expect(find.text('20%'), findsOneWidget);
    expect(find.text('리셋'), findsOneWidget);
    expect(find.text('35분'), findsOneWidget);
  });

  testWidgets('a disabled provider is absent', (t) async {
    await pumpWidgetPage(
      t,
      allSnaps(),
      providers: const [ProviderId.claude, ProviderId.antigravity],
    );
    expect(find.text('X'), findsNothing);
    expect(find.text('87%'), findsNothing);
    // Without Codex the soonest window at 50 %+ is Claude's weekly.
    expect(find.text('3일 8시간'), findsOneWidget);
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
    await t.drag(find.text('A'), const Offset(40, 0));
    await t.pump(const Duration(milliseconds: 400));
    expect(rings, [ProviderId.codex]);

    // Vertical centre of the window: 60.
    for (final id in ProviderId.values) {
      final ring = find.descendant(
        of: find.byKey(ValueKey(id)),
        matching: find.byType(UsageRing),
      );
      expect(t.getCenter(ring).dy, closeTo(60, 0.5), reason: '$id');
    }
    expect(t.getCenter(find.byType(RefreshGlyph)).dy, lessThan(60));
  });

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
