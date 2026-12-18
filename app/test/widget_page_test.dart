import 'package:flutter/gestures.dart';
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
  Size size = const Size(320, 120),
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

  testWidgets('hovering a ring shows its details inside the window', (t) async {
    await pumpWidgetPage(t, allSnaps());
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(find.text('X')));
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 200));
    final title = find.text('Codex · Plus');
    expect(title, findsOneWidget);
    expect(find.text('5시간 87% 사용 · 35분 뒤 리셋'), findsOneWidget);
    // Everything stays inside the 320x120 window.
    final window = Offset.zero & const Size(320, 120);
    for (final text in [title, find.text('주간 31% 사용 · 5일 2시간 뒤 리셋')]) {
      final r = t.getRect(text);
      expect(
        window.contains(r.topLeft) && window.contains(r.bottomRight),
        isTrue,
        reason: '$r',
      );
    }
    await mouse.moveTo(Offset.zero);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.pump();
    expect(find.text('Codex · Plus'), findsNothing);
  });

  testWidgets('hovering the reset clock lists every shown provider', (t) async {
    await pumpWidgetPage(t, allSnaps());
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(find.text('35분')));
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('리셋 시각'), findsOneWidget);
    expect(find.textContaining('Claude 5시간 2시간 10분 뒤'), findsOneWidget);
    expect(find.textContaining('Codex 5시간 35분 뒤'), findsOneWidget);
    expect(find.textContaining('Antigravity'), findsOneWidget);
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
