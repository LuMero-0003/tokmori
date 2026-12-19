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
import 'package:tokmori/shared/balance_strip.dart';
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

/// The three default ring services and DeepSeek (OpenCode Go off).
const withDeepSeek = [
  ProviderId.claude,
  ProviderId.codex,
  ProviderId.antigravity,
  ProviderId.deepseek,
];

void main() {
  test(
    'the consent follows the settings at once; a new grant is new',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      );
      addTearDown(c.dispose);
      final gate = c.read(deepSeekConsentProvider);
      expect(gate.take(), isNull);
      final settings = c.read(settingsProvider.notifier);
      await settings.update(
        (s) => s.copyWith(
          deepseekConsent: true,
          enabled: {...s.enabled, ProviderId.deepseek},
        ),
      );
      final ticket = gate.take()!;
      expect(ticket.valid, isTrue);
      // Off and on again before anything else runs: the old grant is over.
      final off = settings.update(
        (s) => s.copyWith(
          deepseekConsent: false,
          enabled: {...s.enabled}..remove(ProviderId.deepseek),
        ),
      );
      expect(ticket.valid, isFalse);
      await off;
      await settings.update(
        (s) => s.copyWith(
          deepseekConsent: true,
          enabled: {...s.enabled, ProviderId.deepseek},
        ),
      );
      expect(ticket.valid, isFalse);
      expect(gate.take()!.valid, isTrue);
    },
  );

  group('copy', () {
    test('a declined config file has its own calm copy', () {
      final declined = ProviderSnapshot(
        provider: ProviderId.deepseek,
        windows: const [],
        fetchedAt: fixedNow,
        status: SnapshotStatus.needsLogin,
        message: deepSeekDeclinedMessage,
      );
      final copy = statusCopy(declined, fixedNow)!;
      expect(copy.title, '설정 파일이 복잡해 키를 읽지 않았어요');
      expect(copy.detail, contains('DEEPSEEK_API_KEY'));
      expect(
        connectionLabel(ProviderId.deepseek, declined),
        '설정 파일이 복잡해 읽지 않았어요',
      );
      expect(
        connectionLabel(
          ProviderId.deepseek,
          null,
          on: false,
          hint: DeepSeekHint.declined,
        ),
        '설정 파일이 복잡해 읽지 않았어요',
      );
      expect(
        connectionLabel(ProviderId.deepseek, null, on: false),
        '설정을 찾지 못했어요',
      );
    });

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
      expect(balanceAmount(BalanceCurrency.cny, '110.00'), '¥110.00');
      expect(balanceAmount(BalanceCurrency.usd, '5.00'), r'$5.00');
      expect(balanceAmount(BalanceCurrency.cny, '-5.5'), '-¥5.5');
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

    test('the widget amount is rounded as a decimal, never as a double', () {
      String w(String total) => compactBalance(
        Balance(
          currency: BalanceCurrency.cny,
          total: total,
          granted: '0',
          toppedUp: '0',
        ),
      );
      expect(w('110.00'), '¥110');
      expect(w('1.005'), '¥1.01');
      expect(w('2.675'), '¥2.68');
      expect(w('99.994'), '¥99.99');
      expect(w('99.995'), '¥100');
      expect(w('100.5'), '¥101');
      expect(w('999999999999.9999'), '¥1000000000000');
      expect(w('-0.001'), '¥0.00');
      expect(w('-1.005'), '-¥1.01');
      expect(w('7'), '¥7.00');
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

  var hintChecks = 0;
  late List<UsageCollector> lastCollectors;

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
    lastCollectors = collectors;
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
          deepSeekHintProvider.overrideWith((ref) async {
            hintChecks++;
            return hint ? DeepSeekHint.found : DeepSeekHint.none;
          }),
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

  testWidgets('loading DeepSeek never shows a ring', (t) async {
    await pumpIn(
      t,
      const Scaffold(
        body: SizedBox(
          width: 300,
          height: 420,
          child: ProviderCard(
            provider: ProviderId.deepseek,
            snapshot: null,
            now: null,
            ringSize: 180,
          ),
        ),
      ),
    );
    expect(find.byType(UsageRing), findsNothing);
    expect(find.text('잔액'), findsOneWidget);
    await pumpIn(
      t,
      const WidgetPage(providers: withDeepSeek, mori: SizedBox.expand()),
      size: const Size(320, 120),
      snaps: allSnaps(),
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey(ProviderId.deepseek)),
        matching: find.byType(UsageRing),
      ),
      findsNothing,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('widget: four tiles fit; DeepSeek is a balance tile', (t) async {
    await pumpIn(
      t,
      const WidgetPage(providers: withDeepSeek, mori: SizedBox.expand()),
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
      const WidgetPage(providers: withDeepSeek, mori: SizedBox.expand()),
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

  // DeepSeek is a low strip under the ring cards: everything fits in the
  // window without scrolling (at 640x420 the rings may scroll, the strip
  // stays in view), with and without the update banner.
  for (final size in const [
    Size(900, 560),
    Size(640, 420),
    Size(1600, 900),
    Size(2560, 1440),
  ]) {
    for (final banner in [false, true]) {
      testWidgets('dashboard: three rings and the balance strip at $size, '
          'banner $banner', (t) async {
        await pumpIn(
          t,
          DashboardPage(
            providers: withDeepSeek,
            bannerShown: banner,
            banner: banner ? const SizedBox(height: 56) : null,
          ),
          size: size,
        );
        expect(t.takeException(), isNull, reason: 'no overflow');
        expect(find.byType(ProviderCard), findsNWidgets(3));
        final strip = t.getRect(find.byType(BalanceStrip));
        final view = Offset.zero & size;
        expect(view.contains(strip.topLeft), isTrue, reason: '$strip');
        expect(view.contains(strip.bottomRight - const Offset(1, 1)), isTrue);
        expect(strip.height, inInclusiveRange(56, 72));
        expect(find.text('잔액 ¥110.00'), findsOneWidget);
        expect(find.text('충전 100.00 · 무료 10.00'), findsOneWidget);
        // The ring cards scroll (if at all) in their own area above the
        // strip, never under it.
        final area = t.getRect(find.byType(SingleChildScrollView).first);
        expect(area.bottom, lessThanOrEqualTo(strip.top));
        final cards = [
          for (var i = 0; i < 3; i++)
            t.getRect(find.byType(ProviderCard).at(i)),
        ];
        for (var i = 0; i < cards.length; i++) {
          expect(cards[i].top, greaterThanOrEqualTo(area.top));
          for (var j = i + 1; j < cards.length; j++) {
            expect(cards[i].overlaps(cards[j]), isFalse);
          }
        }
        // The strip lines up with the row of ring cards.
        expect(strip.left, closeTo(cards.first.left, 0.5));
        expect(
          strip.right,
          closeTo(cards[cardColumns(size.width, 3) - 1].right, 0.5),
        );
        if (size.width >= 1600 && !banner) {
          // Wide cards (no legend wraps in the test font): all in view.
          for (final r in cards) {
            expect(r.bottom, lessThanOrEqualTo(area.bottom));
          }
        }
      });
    }
  }

  testWidgets('dashboard: only DeepSeek is the strip with a pointer', (
    t,
  ) async {
    await pumpIn(t, const DashboardPage(providers: [ProviderId.deepseek]));
    expect(t.takeException(), isNull);
    expect(find.byType(ProviderCard), findsNothing);
    final strip = t.getRect(find.byType(BalanceStrip));
    expect((strip.center.dy - 280).abs(), lessThan(120), reason: 'centred');
    expect(find.text('사용량 한도가 있는 서비스는 설정에서 켤 수 있어요'), findsOneWidget);
  });

  testWidgets('balance strip: every state has a place', (t) async {
    final cases = <ProviderSnapshot?, String>{
      null: '불러오는 중…',
      dsSnap(available: false): '잔액이 부족해요',
      ProviderSnapshot(
        provider: ProviderId.deepseek,
        windows: const [],
        fetchedAt: fixedNow,
        status: SnapshotStatus.needsLogin,
        message: deepSeekDeclinedMessage,
      ): deepSeekDeclinedMessage,
      dsSnap().copyWith(status: SnapshotStatus.stale): '이전 값',
    };
    for (final e in cases.entries) {
      await pumpIn(
        t,
        Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              child: BalanceStrip(
                provider: ProviderId.deepseek,
                snapshot: e.key,
                now: fixedNow,
              ),
            ),
          ),
        ),
      );
      expect(t.takeException(), isNull);
      expect(find.textContaining(e.value), findsOneWidget, reason: e.value);
    }
  });

  testWidgets('balance strips: several flow in rows', (t) async {
    expect(balanceStripColumns(860, 2), 2);
    expect(balanceStripColumns(600, 2), 1);
    expect(balanceStripColumns(2000, 1), 1);
  });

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
    // DeepSeek and OpenCode Go.
    expect(find.text('실험적'), findsNWidgets(2));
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

  testWidgets('settings: a service that is on is never collected twice', (
    t,
  ) async {
    await pumpIn(
      t,
      const SettingsPage(),
      size: const Size(900, 1400),
      settings: const Settings(
        enabled: {ProviderId.claude, ProviderId.antigravity},
      ),
      // Antigravity is on but has no snapshot yet; Codex is off.
      snaps: {ProviderId.claude: claudeSnap()},
    );
    await t.pump(const Duration(milliseconds: 100));
    int calls(ProviderId id) => lastCollectors
        .whereType<FakeCollector>()
        .firstWhere((c) => c.id == id)
        .calls;
    expect(calls(ProviderId.antigravity), 0);
    expect(calls(ProviderId.codex), 1);
    expect(find.text('확인하고 있어요'), findsOneWidget);
  });

  testWidgets('the DeepSeek offer is looked at again when settings open', (
    t,
  ) async {
    hintChecks = 0;
    final open = ValueNotifier(true);
    await pumpIn(
      t,
      ValueListenableBuilder<bool>(
        valueListenable: open,
        builder: (_, on, _) => on ? const SettingsPage() : const SizedBox(),
      ),
      size: const Size(900, 1400),
    );
    expect(hintChecks, 1);
    open.value = false;
    await t.pump();
    await t.pump();
    open.value = true;
    await t.pump(const Duration(milliseconds: 100));
    expect(hintChecks, 2);
  });

  testWidgets('no hint check while the offer cannot show', (t) async {
    hintChecks = 0;
    await pumpIn(
      t,
      const DashboardPage(
        providers: [ProviderId.claude],
        notice: DeepSeekNotice(),
      ),
      settings: const Settings(deepseekHintDismissed: true),
    );
    expect(hintChecks, 0);
  });
}
