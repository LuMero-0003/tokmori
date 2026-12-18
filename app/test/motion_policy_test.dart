import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/main.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

double _luminance(Color c) {
  double ch(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double contrast(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

Future<ProviderContainer> pumpApp(WidgetTester t, {Settings? settings}) async {
  t.view.physicalSize = const Size(900, 560);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await writeSettings(prefs, settings ?? const Settings());
  final snaps = allSnaps();
  final poller = UsagePoller(
    collectors: [for (final s in snaps.values) FakeCollector(s)],
    initial: snaps,
  );
  addTearDown(poller.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        pollerProvider.overrideWithValue(poller),
        snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
        clockProvider.overrideWithValue(() => fixedNow),
      ],
      child: const TokmoriApp(),
    ),
  );
  await t.pump();
  return ProviderScope.containerOf(t.element(find.byType(TokmoriApp)));
}

void main() {
  test('both themes keep body and muted text at 4.5:1 or more', () {
    for (final p in [TokPalette.light, TokPalette.dark]) {
      for (final surface in [p.background, p.card]) {
        expect(contrast(p.text, surface), greaterThanOrEqualTo(4.5));
        expect(contrast(p.mutedText, surface), greaterThanOrEqualTo(4.5));
        // Focus line.
        expect(contrast(p.link, surface), greaterThanOrEqualTo(3));
      }
    }
  });

  test('lifecycle hidden or paused counts as hidden; focus loss does not', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final v = c.read(appVisibleProvider.notifier);
    v.setLifecycle(AppLifecycleState.inactive);
    expect(c.read(appVisibleProvider), isTrue);
    v.setLifecycle(AppLifecycleState.hidden);
    expect(c.read(appVisibleProvider), isFalse);
    v.setLifecycle(AppLifecycleState.resumed);
    expect(c.read(appVisibleProvider), isTrue);
    v.set(false);
    expect(c.read(appVisibleProvider), isFalse);
    v.set(true);
    expect(c.read(appVisibleProvider), isTrue);
  });

  testWidgets('hidden: no frames are scheduled (Mori, rings, clock)', (
    t,
  ) async {
    final c = await pumpApp(t);
    await t.pump(const Duration(milliseconds: 100));
    // Mori keeps the app animating while shown.
    expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
    c.read(appVisibleProvider.notifier).set(false);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
    // Visible again: running.
    c.read(appVisibleProvider.notifier).set(true);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
  });

  testWidgets('Windows "animation effects off" reaches every widget', (
    t,
  ) async {
    final c = await pumpApp(t);
    c.read(reduceMotionProvider.notifier).set(true);
    await t.pump();
    final ctx = t.element(find.text('토큰모리'));
    expect(MediaQuery.disableAnimationsOf(ctx), isTrue);
    // Rings show their final values at once.
    expect(find.text('42%'), findsNWidgets(2));
  });
}
