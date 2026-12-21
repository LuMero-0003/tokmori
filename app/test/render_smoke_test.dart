import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/desktop/dashboard_page.dart';
import 'package:tokmori/desktop/settings_page.dart';
import 'package:tokmori/desktop/update_controller.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/main.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/mori_lines.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Future<void> pumpAt(
  WidgetTester t,
  Size size,
  Brightness brightness,
  Widget page,
  Map<ProviderId, ProviderSnapshot> snaps,
) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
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
      child: MaterialApp(theme: tokTheme(brightness), home: page),
    ),
  );
  await t.pump();
}

void main() {
  final cases = {
    'all ok': allSnaps(),
    'mixed states': {
      ProviderId.claude: claudeSnap(
        status: SnapshotStatus.stale,
        message: 'Claude 사용량을 가져오지 못했어요',
      ),
      ProviderId.codex: ProviderSnapshot(
        provider: ProviderId.codex,
        windows: const [],
        fetchedAt: fixedNow,
        status: SnapshotStatus.notInstalled,
        message: 'Codex CLI를 설치하고 로그인해 주세요',
      ),
      ProviderId.antigravity: agySnap(week: 100),
    },
    'empty': <ProviderId, ProviderSnapshot>{},
  };

  for (final b in Brightness.values) {
    for (final e in cases.entries) {
      testWidgets('dashboard 900x560 ${b.name} ${e.key}', (t) async {
        await pumpAt(
          t,
          const Size(900, 560),
          b,
          const DashboardPage(),
          e.value,
        );
        expect(t.takeException(), isNull);
        expect(find.text('토큰모리'), findsOneWidget);
      });
      testWidgets('widget 320x120 ${b.name} ${e.key}', (t) async {
        await pumpAt(t, const Size(320, 120), b, const WidgetPage(), e.value);
        expect(t.takeException(), isNull);
      });
      testWidgets('widget with mori slot ${b.name} ${e.key}', (t) async {
        await pumpAt(
          t,
          const Size(320, 120),
          b,
          const WidgetPage(mori: SizedBox.expand()),
          e.value,
        );
        expect(t.takeException(), isNull);
      });
      testWidgets('dashboard 640x420 ${b.name} ${e.key}', (t) async {
        await pumpAt(
          t,
          const Size(640, 420),
          b,
          const DashboardPage(),
          e.value,
        );
        expect(t.takeException(), isNull);
      });
    }
  }

  test('updatedAgoText', () {
    expect(updatedAgoText(fixedNow, fixedNow), '방금 갱신');
    expect(
      updatedAgoText(fixedNow.subtract(const Duration(minutes: 3)), fixedNow),
      '3분 전 갱신',
    );
    expect(
      updatedAgoText(fixedNow.subtract(const Duration(hours: 2)), fixedNow),
      '2시간 전 갱신',
    );
  });

  for (final theme in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('app in widget mode ${theme.name}', (t) async {
      await pumpApp(
        t,
        const Size(320, 120),
        Settings(lastMode: WindowMode.widget, themeMode: theme),
      );
      expect(t.takeException(), isNull);
      expect(find.byType(WidgetPage), findsOneWidget);
    });
    testWidgets('app dashboard and settings ${theme.name}', (t) async {
      await pumpApp(t, const Size(900, 560), Settings(themeMode: theme));
      expect(find.byType(DashboardPage), findsOneWidget);
      await t.tap(find.byTooltip('설정 (Ctrl+,)'));
      await t.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('dashboard shortcuts: F5, Ctrl+, and Esc', (t) async {
    final collectors = await pumpApp(t, const Size(900, 560), const Settings());
    final before = [for (final c in collectors) c.calls];
    // Held down: key repeats do not start more refreshes.
    // Each wait outlasts a refresh (Refreshing.minShown), so a repeat
    // that acted would start a new one.
    await t.sendKeyDownEvent(LogicalKeyboardKey.f5);
    await t.pump(const Duration(seconds: 1));
    for (var r = 0; r < 3; r++) {
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.f5);
      await t.pump(const Duration(seconds: 1));
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.f5);
    await t.pumpAndSettle();
    for (var i = 0; i < collectors.length; i++) {
      expect(collectors[i].calls, before[i] + 1);
    }
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.comma);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byTooltip('뒤로 (Esc)'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    // Focus is back on the dashboard: the shortcuts still work.
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.comma);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('"위젯으로 실행하기" only shows with auto-start on', (t) async {
    await pumpApp(t, const Size(900, 900), const Settings());
    await t.tap(find.byTooltip('설정 (Ctrl+,)'));
    await t.pumpAndSettle();
    final sub = find.text('위젯으로 실행하기');
    await t.scrollUntilVisible(
      find.text('Windows 시작 시 자동 실행'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(sub, findsOneWidget);
    await t.tap(find.text('Windows 시작 시 자동 실행'));
    await t.pumpAndSettle();
    expect(sub, findsNothing);
    await t.tap(find.text('Windows 시작 시 자동 실행'));
    await t.pumpAndSettle();
    expect(sub, findsOneWidget);
    await t.tap(sub);
    await t.pumpAndSettle();
    final container = ProviderScope.containerOf(
      t.element(find.byType(SettingsPage)),
    );
    expect(container.read(settingsProvider).launchWidgetAtStartup, isTrue);
  });

  testWidgets('widget: a ring click tells the window the ring shows', (
    t,
  ) async {
    await pumpApp(
      t,
      const Size(320, 120),
      const Settings(lastMode: WindowMode.widget),
    );
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('C'));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 900));
    expect(find.textContaining('Claude 5시간 42% 사용'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('widget: the 5시간 / 주간 label switches the view, is '
      'remembered, and Mori follows it', (t) async {
    await pumpApp(
      t,
      const Size(320, 120),
      const Settings(lastMode: WindowMode.widget),
    );
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('5시간'));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    final container = ProviderScope.containerOf(
      t.element(find.byType(WidgetPage)),
    );
    expect(container.read(settingsProvider).widgetPeriod, WidgetPeriod.weekly);
    expect(
      readSettings(container.read(sharedPrefsProvider)).widgetPeriod,
      WidgetPeriod.weekly,
    );
    expect(find.text('주간'), findsOneWidget);
    expect(find.text('55%'), findsOneWidget);
    await t.tap(find.text('C'));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 900));
    expect(find.textContaining('Claude 주간 55% 사용'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('without Mori, cards and rings are not buttons', (t) async {
    await pumpApp(t, const Size(900, 560), const Settings(showMori: false));
    await t.pump(const Duration(seconds: 1));
    final handle = t.ensureSemantics();
    expect(
      find.bySemanticsLabel(RegExp('Codex')).evaluate().where((e) {
        final node = t.getSemantics(find.byWidget(e.widget));
        return node.flagsCollection.isButton;
      }),
      isEmpty,
    );
    handle.dispose();
    await pumpApp(
      t,
      const Size(320, 120),
      const Settings(lastMode: WindowMode.widget, showMori: false),
    );
    await t.pump(const Duration(seconds: 1));
    expect(find.bySemanticsLabel('리셋 시각'), findsNothing);
    // Only the 5시간 / 주간 switch (it needs no Mori).
    final clickable = find.byWidgetPredicate(
      (w) => w is MouseRegion && w.cursor == SystemMouseCursors.click,
    );
    expect(
      find.descendant(of: find.byType(WidgetPage), matching: clickable),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byWidgetPredicate((w) => w is Tooltip && w.message == '주간 보기'),
        matching: clickable,
      ),
      findsOneWidget,
    );
  });

  testWidgets('clicking a card makes Mori tell its usage', (t) async {
    await pumpApp(t, const Size(900, 560), const Settings());
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('Codex · Plus'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 900));
    expect(find.text('Codex 5시간 87% 사용 · 35분 뒤 리셋'), findsOneWidget);
    await t.tap(find.text('Claude · Pro'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 900));
    expect(find.text('Claude 주간 55% 사용 · 3일 8시간 뒤 리셋'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('Mori says an idle line every 2-5 minutes on the dashboard', (
    t,
  ) async {
    await pumpApp(
      t,
      const Size(900, 560),
      const Settings(),
      chatter: MoriChatter(random: Random(4)),
    );
    bool idleShown() => MoriLines.idle
        .followedBy(MoriLines.mutter)
        .followedBy(MoriLines.stage.values.expand((l) => l))
        .followedBy(MoriLines.morning)
        .followedBy(MoriLines.afternoon)
        .followedBy(MoriLines.evening)
        .followedBy(MoriLines.night)
        .any((l) => find.text(l).evaluate().isNotEmpty);
    await t.pump(const Duration(minutes: 1, seconds: 59));
    expect(idleShown(), isFalse, reason: 'not before 2 minutes');
    var seen = false;
    for (var s = 0; s < 190 && !seen; s++) {
      await t.pump(const Duration(seconds: 1));
      seen = idleShown();
    }
    expect(seen, isTrue, reason: 'one within 5 minutes');
    // It goes away on its own.
    await t.pump(const Duration(seconds: 4));
    await t.pump(const Duration(milliseconds: 300));
    expect(idleShown(), isFalse);
  });

  for (final size in [const Size(900, 560), const Size(640, 420)]) {
    testWidgets('dashboard with update banner $size', (t) async {
      await pumpApp(t, size, const Settings(), update: true);
      expect(find.text('새 버전 0.2.0이 있어요'), findsOneWidget);
      expect(find.text('지금 업데이트'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('640x420 with banner: every limit can be scrolled to', (t) async {
    await pumpApp(t, const Size(640, 420), const Settings(), update: true);
    await t.pump(const Duration(seconds: 1));
    expect(t.takeException(), isNull);
    final last = find.text('주간 한도만 제공');
    await t.scrollUntilVisible(
      last,
      80,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pump(const Duration(milliseconds: 300));
    expect(last.hitTestable(), findsOneWidget);
    // Header and bottom strip stay put.
    expect(find.text('토큰모리').hitTestable(), findsOneWidget);
  });

  testWidgets('no services: one hint in dashboard and widget', (t) async {
    await pumpAt(
      t,
      const Size(900, 560),
      Brightness.light,
      const DashboardPage(providers: []),
      allSnaps(),
    );
    expect(find.text('설정에서 서비스를 켜 주세요'), findsOneWidget);
    await pumpAt(
      t,
      const Size(320, 120),
      Brightness.light,
      const WidgetPage(providers: []),
      allSnaps(),
    );
    expect(find.text('설정에서 서비스를 켜 주세요'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('settings page changes reach the real poller', (t) async {
    // The real pollerProvider, only the collectors are fakes.
    final collectors = [for (final s in allSnaps().values) FakeCollector(s)];
    t.view.physicalSize = const Size(900, 560);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          collectorsProvider.overrideWithValue(collectors),
          clockProvider.overrideWithValue(() => fixedNow),
        ],
        child: const TokmoriApp(),
      ),
    );
    // Mori keeps animating, so no pumpAndSettle here.
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    final container = ProviderScope.containerOf(
      t.element(find.byType(TokmoriApp)),
    );
    final poller = container.read(pollerProvider);
    expect(poller.interval, const Duration(minutes: 5));
    expect([for (final c in collectors) c.calls], [1, 1, 1]);
    await t.pump(const Duration(seconds: 1));
    // Centre and legend count to the same value.
    expect(find.text('42%'), findsNWidgets(2));

    await t.tap(find.byTooltip('설정 (Ctrl+,)'));
    await t.pumpAndSettle();
    await t.tap(find.text('15분'));
    await t.pumpAndSettle();
    expect(readSettings(prefs).pollMinutes, 15);
    expect(identical(container.read(pollerProvider), poller), isTrue);
    expect(poller.interval, const Duration(minutes: 15));
    // Changing the interval does not collect again.
    expect([for (final c in collectors) c.calls], [1, 1, 1]);
  });

  testWidgets(
    'time moves countdowns without a new fetch; paused while hidden',
    (t) async {
      var now = fixedNow;
      t.view.physicalSize = const Size(900, 560);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final snaps = allSnaps();
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
            clockProvider.overrideWithValue(() => now),
          ],
          child: MaterialApp(
            theme: tokTheme(Brightness.light),
            home: const Column(
              children: [
                Expanded(child: DashboardPage()),
                SizedBox(height: 120, width: 320, child: WidgetPage()),
              ],
            ),
          ),
        ),
      );
      await t.pump();
      expect(find.text('3분 전 갱신'), findsOneWidget);
      expect(find.text('35분'), findsOneWidget);

      now = now.add(const Duration(minutes: 10));
      await t.pump(NowTicker.period);
      expect(find.text('13분 전 갱신'), findsOneWidget);
      expect(find.text('25분'), findsOneWidget);

      final container = ProviderScope.containerOf(
        t.element(find.byType(DashboardPage)),
      );
      container.read(appVisibleProvider.notifier).set(false);
      await t.pump();
      now = now.add(const Duration(minutes: 10));
      await t.pump(NowTicker.period * 3);
      expect(find.text('13분 전 갱신'), findsOneWidget);

      // Shown again: the current time at once, no wait for the next tick.
      container.read(appVisibleProvider.notifier).set(true);
      await t.pump();
      expect(find.text('23분 전 갱신'), findsOneWidget);
      expect(find.text('15분'), findsOneWidget);
    },
  );
}

class _AvailableUpdate extends UpdateNotifier {
  @override
  UpdateStatus build() => UpdateStatus(
    currentVersion: '0.1.0',
    available: const ReleaseInfo(version: '0.2.0', notes: '', assets: []),
  );
}

Future<List<FakeCollector>> pumpApp(
  WidgetTester t,
  Size size,
  Settings settings, {
  bool update = false,
  MoriChatter? chatter,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await writeSettings(prefs, settings);
  final snaps = allSnaps();
  final collectors = [for (final s in snaps.values) FakeCollector(s)];
  final poller = UsagePoller(collectors: collectors, initial: snaps);
  addTearDown(poller.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        pollerProvider.overrideWithValue(poller),
        snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
        clockProvider.overrideWithValue(() => fixedNow),
        if (update) updateProvider.overrideWith(_AvailableUpdate.new),
      ],
      child: TokmoriApp(chatter: chatter),
    ),
  );
  await t.pump();
  return collectors;
}
