import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Future<void> pumpWidgetPage(
  WidgetTester t,
  Map<ProviderId, ProviderSnapshot> snaps, {
  List<ProviderId> providers = ProviderId.values,
}) async {
  t.view.physicalSize = const Size(320, 120);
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
        home: WidgetPage(providers: providers),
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

  test('widgetCountdown falls back to the soonest overall', () {
    final snaps = [claudeSnap(fiveHour: 10, week: 20)];
    expect(widgetCountdown(snaps, fixedNow), '리셋 2시간 10분');
    expect(widgetCountdown(const [], fixedNow), '');
  });
}

