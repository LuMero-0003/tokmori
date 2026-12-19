import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/dashboard_page.dart';
import 'package:tokmori/desktop/deepseek_ui.dart';
import 'package:tokmori/desktop/settings_page.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/mori.dart';
import 'package:tokmori/shared/mori_reaction.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/shared/summary.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_lines.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

ProviderSnapshot ds(SnapshotStatus status, {bool cached = false}) =>
    ProviderSnapshot(
      provider: ProviderId.deepseek,
      windows: const [],
      fetchedAt: fixedNow,
      status: status,
      balances: cached ? dsSnap().balances : const [],
    );

void main() {
  group('copy', () {
    test('status copy for every DeepSeek state', () {
      expect(statusCopy(dsSnap(), fixedNow), isNull);
      expect(statusCopy(dsSnap(available: false), fixedNow)!.title, '잔액이 부족해요');
      expect(
        statusCopy(ds(SnapshotStatus.needsLogin), fixedNow)!.title,
        '키를 찾지 못했어요',
      );
      expect(
        statusCopy(ds(SnapshotStatus.needsLogin), fixedNow)!.detail,
        contains('DEEPSEEK_API_KEY'),
      );
      expect(
        statusCopy(ds(SnapshotStatus.rejected), fixedNow)!.title,
        '키가 거절됐어요',
      );
      expect(
        statusCopy(ds(SnapshotStatus.stale), fixedNow)!.detail,
        '잠시 후 다시 시도해요',
      );
      final old = statusCopy(
        ds(SnapshotStatus.stale, cached: true),
        fixedNow.add(const Duration(minutes: 8)),
      )!;
      expect(old.title, '이전 값 · 8분 전 갱신');
      expect(old.detail, '잠시 후 다시 시도해요');
    });

    test('amounts, tray line and Mori summary never show a percent', () {
      expect(balanceAmount('CNY', '110.00'), '¥110.00');
      expect(balanceAmount('USD', '5.00'), r'$5.00');
      expect(balanceAmount('EUR', '1.00'), '1.00 EUR');
      expect(providerLine(dsSnap()), 'DeepSeek ¥110.00');
      expect(
        providerLine(dsSnap(available: false)),
        'DeepSeek ¥110.00 · 잔액 부족',
      );
      final say = providerSummary(ProviderId.deepseek, dsSnap(), fixedNow);
      expect(say, 'DeepSeek 잔액 ¥110.00');
      expect(say, isNot(contains('%')));
      // The busiest-service line ignores the balance.
      expect(
        moriSummary({
          ProviderId.deepseek: dsSnap(),
          ProviderId.codex: codexSnap(),
        }, fixedNow),
        startsWith('Codex'),
      );
    });

    test('a balance card does not stop the reset reaction', () {
      final r = MoriReactions();
      final before = {
        ProviderId.codex: codexSnap(fiveHour: 90),
        ProviderId.deepseek: dsSnap(),
      };
      r.update(before, fixedNow);
      final after = {
        ProviderId.codex: codexSnap(fiveHour: 5),
        ProviderId.deepseek: dsSnap(),
      };
      expect(
        r.update(after, fixedNow.add(const Duration(hours: 6))),
        isNotNull,
      );
    });

    test('the notice shows only with a hint, off, not dismissed', () {
      const s = Settings();
      expect(deepSeekNoticeShown(s, hint: true), isTrue);
      expect(deepSeekNoticeShown(s, hint: false), isFalse);
      expect(
        deepSeekNoticeShown(
          s.copyWith(deepseekHintDismissed: true),
          hint: true,
        ),
        isFalse,
      );
      expect(
        deepSeekNoticeShown(
          s.copyWith(
            enabled: {...s.enabled, ProviderId.deepseek},
            deepseekConsent: true,
          ),
          hint: true,
        ),
        isFalse,
      );
    });
  });

  Future<void> pumpIn(
    WidgetTester t,
    Widget child, {
    Map<ProviderId, ProviderSnapshot>? snaps,
    Size size = const Size(900, 560),
    Settings settings = const Settings(),
    bool hint = true,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(prefs, settings);
    final shown = snaps ?? {...allSnaps(), ProviderId.deepseek: dsSnap()};
    final collectors = <UsageCollector>[
      for (final s in shown.values) FakeCollector(s),
      for (final s in allSnaps().values)
        if (!shown.containsKey(s.provider)) FakeCollector(s),
    ];
    final poller = UsagePoller(collectors: collectors, initial: shown);
    addTearDown(poller.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          pollerProvider.overrideWithValue(poller),
          collectorsProvider.overrideWithValue(collectors),
          snapshotsProvider.overrideWith((ref) => Stream.value(shown)),
          clockProvider.overrideWithValue(() => fixedNow),
          deepSeekHintProvider.overrideWithValue(hint),
        ],
        child: MaterialApp(theme: tokTheme(Brightness.light), home: child),
      ),
    );
    await t.pump(const Duration(seconds: 2));
  }

  testWidgets('balance card: amount and parts, no ring', (t) async {
    await pumpIn(
      t,
      Scaffold(
        body: SizedBox(
          width: 300,
          height: 420,
          child: ProviderCard(
            provider: ProviderId.deepseek,
            snapshot: dsSnap(available: false),
            now: fixedNow,
            ringSize: 180,
          ),
        ),
      ),
    );
    expect(find.text('¥110.00'), findsOneWidget);
    expect(find.text('충전 100.00 · 무료 10.00'), findsOneWidget);
    expect(find.text('잔액이 부족해요'), findsOneWidget);
    expect(find.byType(UsageRing), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('widget: four tiles fit; DeepSeek is a balance tile', (t) async {
    await pumpIn(
      t,
      const WidgetPage(providers: ProviderId.values, mori: SizedBox.expand()),
      size: const Size(320, 120),
    );
    expect(t.takeException(), isNull);
    expect(find.text('DS'), findsOneWidget);
    expect(find.text('¥110'), findsOneWidget);
    // The tiles stay clear of Mori and the clock.
    final rings = t.getRect(find.byKey(const ValueKey('widget-rings')));
    final clock = t.getRect(find.byKey(const ValueKey('widget-reset')));
    expect(rings.right, lessThanOrEqualTo(clock.left + 0.5));
    expect(rings.left, greaterThanOrEqualTo(4 + 8 + 60.0 - 0.5));
  });

  testWidgets('widget: four tiles at 2x text and a low balance', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpIn(
      t,
      const WidgetPage(providers: ProviderId.values, mori: SizedBox.expand()),
      size: const Size(320, 120),
      snaps: {...allSnaps(), ProviderId.deepseek: dsSnap(available: false)},
    );
    expect(t.takeException(), isNull);
    // The reset clock never names DeepSeek.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('widget-reset')),
        matching: find.text('DeepSeek'),
      ),
      findsNothing,
    );
  });

  for (final size in const [Size(900, 560), Size(640, 420), Size(1600, 900)]) {
    testWidgets('dashboard with four cards at $size', (t) async {
      await pumpIn(
        t,
        const DashboardPage(providers: ProviderId.values),
        size: size,
      );
      expect(t.takeException(), isNull);
      expect(find.byType(ProviderCard), findsNWidgets(4));
      expect(find.text('¥110.00'), findsOneWidget);
    });
  }

  testWidgets('dashboard: checking, empty, notice', (t) async {
    await pumpIn(t, const DashboardPage(checking: true));
    expect(find.text('서비스를 확인하고 있어요'), findsOneWidget);
    expect(find.byType(ProviderCard), findsNothing);

    var opened = 0;
    await pumpIn(
      t,
      DashboardPage(providers: const [], onOpenSettings: () => opened++),
    );
    expect(find.text('연결된 서비스가 없어요'), findsOneWidget);
    await t.tap(find.text('설정 열기'));
    expect(opened, 1);

    await pumpIn(
      t,
      const DashboardPage(
        providers: [ProviderId.claude],
        notice: DeepSeekNotice(),
      ),
    );
    expect(find.text('DeepSeek을 연결할 수 있어요'), findsOneWidget);
    await t.tap(find.text('닫기'));
    await t.pump();
    expect(find.text('DeepSeek을 연결할 수 있어요'), findsNothing);
    final c = ProviderScope.containerOf(t.element(find.byType(DashboardPage)));
    expect(c.read(settingsProvider).deepseekHintDismissed, isTrue);
  });

  testWidgets('connect asks first; cancel keeps it off', (t) async {
    await pumpIn(
      t,
      const DashboardPage(
        providers: [ProviderId.claude],
        notice: DeepSeekNotice(),
      ),
    );
    final c = ProviderScope.containerOf(t.element(find.byType(DashboardPage)));
    await t.tap(find.text('연결'));
    await t.pumpAndSettle();
    expect(find.textContaining('DeepSeek API 키를 읽습니다'), findsOneWidget);
    await t.tap(find.text('취소'));
    await t.pumpAndSettle();
    expect(
      c.read(settingsProvider).enabled,
      isNot(contains(ProviderId.deepseek)),
    );
    expect(c.read(settingsProvider).deepseekConsent, isFalse);

    await t.tap(find.text('연결'));
    await t.pumpAndSettle();
    await t.tap(find.text('동의하고 켜기'));
    await t.pumpAndSettle();
    expect(c.read(settingsProvider).enabled, contains(ProviderId.deepseek));
    expect(c.read(settingsProvider).deepseekConsent, isTrue);
  });

  testWidgets('settings: statuses, experimental, consent and off', (t) async {
    await pumpIn(
      t,
      const SettingsPage(),
      size: const Size(900, 1400),
      settings: const Settings(enabled: {ProviderId.claude, ProviderId.codex}),
      snaps: {
        ProviderId.claude: claudeSnap(),
        ProviderId.codex: ProviderSnapshot(
          provider: ProviderId.codex,
          windows: const [],
          fetchedAt: fixedNow,
          status: SnapshotStatus.notInstalled,
        ),
        // Antigravity is off: probed once by the page.
      },
    );
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('연결됨'), findsWidgets);
    expect(find.text('설치가 필요해요'), findsOneWidget);
    expect(find.text('실험적'), findsOneWidget);
    expect(find.text('연결할 수 있어요'), findsOneWidget);

    final c = ProviderScope.containerOf(t.element(find.byType(SettingsPage)));
    final dsSwitch = find.byKey(const ValueKey('switch-deepseek'));
    await t.tap(dsSwitch);
    await t.pumpAndSettle();
    await t.tap(find.text('동의하고 켜기'));
    await t.pumpAndSettle();
    expect(c.read(settingsProvider).deepseekConsent, isTrue);
    expect(c.read(settingsProvider).enabled, contains(ProviderId.deepseek));

    await t.tap(dsSwitch);
    await t.pumpAndSettle();
    expect(find.textContaining('DeepSeek API 키를 읽습니다'), findsNothing);
    expect(c.read(settingsProvider).deepseekConsent, isFalse);
    expect(
      c.read(settingsProvider).enabled,
      isNot(contains(ProviderId.deepseek)),
    );
  });
}
