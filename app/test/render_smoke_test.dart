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
      await t.tap(find.byTooltip('설정'));
      await t.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  for (final size in [const Size(900, 560), const Size(640, 420)]) {
    testWidgets('dashboard with update banner $size', (t) async {
      await pumpApp(t, size, const Settings(), update: true);
      expect(find.text('새 버전 0.2.0이 있어요'), findsOneWidget);
      expect(find.text('지금 업데이트'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('settings page changes persist', (t) async {
    await pumpApp(t, const Size(900, 560), const Settings());
    await t.tap(find.byTooltip('설정'));
    await t.pumpAndSettle();
    await t.tap(find.text('15분'));
    await t.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(readSettings(prefs).pollMinutes, 15);
  });

  testWidgets('dashboard shows minutes since last update', (t) async {
    await pumpAt(
      t,
      const Size(900, 560),
      Brightness.light,
      const DashboardPage(),
      allSnaps(),
    );
    expect(find.text('3분 전 갱신'), findsOneWidget);
  });
}

class _AvailableUpdate extends UpdateNotifier {
  @override
  UpdateStatus build() => UpdateStatus(
    currentVersion: '0.1.0',
    available: const ReleaseInfo(version: '0.2.0', notes: '', assets: []),
  );
}

Future<void> pumpApp(
  WidgetTester t,
  Size size,
  Settings settings, {
  bool update = false,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await writeSettings(prefs, settings);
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
        if (update) updateProvider.overrideWith(_AvailableUpdate.new),
      ],
      child: const TokmoriApp(),
    ),
  );
  await t.pump();
}
