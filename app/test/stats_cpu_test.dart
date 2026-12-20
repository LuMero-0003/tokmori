// Statistics work only when something changed (review A9).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/stats_state.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

class _Now extends NowTicker {
  _Now(this.start);
  final DateTime start;
  @override
  DateTime build() => start;
  void set(DateTime t) => state = t;
}

class _Fixed extends StatsController {
  _Fixed(this.data);
  final StatsData data;
  @override
  StatsData build() {
    super.build();
    return data;
  }
}

const StatsView view = (
  period: StatsPeriod.week,
  trend: ProviderId.claude,
  rankBy: RankBy.project,
  filter: RankFilter.both,
);

Future<ProviderContainer> container({
  required DateTime now,
  StatsData? data,
  List<SummaryInput>? runs,
  bool statsOn = true,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await writeSettings(prefs, const Settings().copyWith(statsEnabled: statsOn));
  final c = ProviderContainer(
    overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      nowProvider.overrideWith(() => _Now(now)),
      statsDirProvider.overrideWithValue('unused'),
      if (data != null) statsProvider.overrideWith(() => _Fixed(data)),
      statsSummarizerProvider.overrideWithValue((input) async {
        runs?.add(input);
        return input.run();
      }),
    ],
  );
  return c;
}

void main() {
  test('the summary is worked out again for new data, another view or a '
      'new day; not on a clock tick', () async {
    final now = DateTime(2026, 12, 18, 12);
    final runs = <SummaryInput>[];
    final c = await container(
      now: now,
      runs: runs,
      data: const StatsData(loaded: true),
    );
    addTearDown(c.dispose);
    c.listen(statsSummaryProvider(view), (_, _) {});
    await c.read(statsSummaryProvider(view).future);
    expect(runs, hasLength(1));

    final clock = c.read(nowProvider.notifier) as _Now;
    for (var i = 1; i <= 10; i++) {
      clock.set(now.add(Duration(seconds: 30 * i)));
      await Future<void>.delayed(Duration.zero);
    }
    await c.read(statsSummaryProvider(view).future);
    expect(runs, hasLength(1), reason: 'ten ticks, same day');

    clock.set(DateTime(2026, 12, 19, 0, 0, 30));
    await Future<void>.delayed(Duration.zero);
    await c.read(statsSummaryProvider(view).future);
    expect(runs, hasLength(2), reason: 'midnight');
    expect(runs.last.now, DateTime(2026, 12, 19, 0, 0, 30));

    const other = (
      period: StatsPeriod.month,
      trend: ProviderId.claude,
      rankBy: RankBy.project,
      filter: RankFilter.both,
    );
    c.listen(statsSummaryProvider(other), (_, _) {});
    await c.read(statsSummaryProvider(other).future);
    expect(runs, hasLength(3));
  });

  test('review 0.3.5 #10: a scan that ended after the clock tick still '
      'counts its newest samples', () async {
    final now = DateTime(2026, 12, 18, 12);
    final runs = <SummaryInput>[];
    final scannedAt = now.add(const Duration(seconds: 25));
    final c = await container(
      now: now,
      runs: runs,
      data: StatsData(loaded: true, scannedAt: scannedAt),
    );
    addTearDown(c.dispose);
    c.listen(statsSummaryProvider(view), (_, _) {});
    await c.read(statsSummaryProvider(view).future);
    expect(runs.single.now, scannedAt);
  });

  test('review 0.3.5 #10: the forecast reads only recent samples', () {
    final t0 = fixedNow;
    final old = [
      for (var i = 0; i < 500; i++)
        UsageSample(
          time: t0.subtract(Duration(hours: 3, minutes: i)),
          provider: ProviderId.claude,
          window: '5h',
          label: '5시간',
          percent: 1,
          resetAt: t0,
        ),
    ];
    final recent = recentSamples(
      StatsData(loaded: true, samples: old, scannedAt: t0),
    );
    expect(recent, isEmpty);
  });

  test('the forecast follows the clock', () async {
    final t0 = fixedNow;
    UsageSample at(int min, double v) => UsageSample(
      time: t0.add(Duration(minutes: min)),
      provider: ProviderId.claude,
      window: '5h',
      label: '5시간',
      percent: v,
      resetAt: t0.add(const Duration(hours: 4)),
    );
    final data = StatsData(
      loaded: true,
      samples: [at(0, 40), at(10, 45), at(20, 50), at(25, 53)],
    );
    final c = await container(
      now: t0.add(const Duration(minutes: 25)),
      data: data,
    );
    addTearDown(c.dispose);
    c.listen(statsForecastProvider(ProviderId.claude), (_, _) {});
    final first = c.read(statsForecastProvider(ProviderId.claude))!;
    (c.read(nowProvider.notifier) as _Now).set(
      t0.add(const Duration(minutes: 27)),
    );
    final later = c.read(statsForecastProvider(ProviderId.claude))!;
    expect(later.eta, first.eta - const Duration(minutes: 2));
  });

  testWidgets('statistics data is released a while after the page closed', (
    t,
  ) async {
    final c = await container(now: fixedNow, data: const StatsData());
    addTearDown(c.dispose);
    final sub = c.listen(statsProvider, (_, _) {});
    final first = c.read(statsProvider.notifier);
    sub.close();
    await t.pump(const Duration(minutes: 1));
    expect(identical(c.read(statsProvider.notifier), first), isTrue);
    // Reading it again (no listener) does not keep it forever either.
    await t.pump(StatsController.retain);
    expect(identical(c.read(statsProvider.notifier), first), isFalse);
  });

  testWidgets('no periodic scans while the window is hidden; one when it is '
      'shown after a scan came due', (t) async {
    final c = await container(now: fixedNow, statsOn: false);
    addTearDown(c.dispose);
    c.listen(statsProvider, (_, _) {});
    final ctl = c.read(statsProvider.notifier);
    ctl.open();
    expect(ctl.scanRequests, 1);
    await t.pump(StatsController.every);
    expect(ctl.scanRequests, 2);

    c.read(appVisibleProvider.notifier).set(false);
    await t.pump(StatsController.every * 3);
    expect(ctl.scanRequests, 2);
    c.read(appVisibleProvider.notifier).set(true);
    await t.pump();
    expect(ctl.scanRequests, 3, reason: 'one came due meanwhile');
    await t.pump(StatsController.every);
    expect(ctl.scanRequests, 4);

    // Hidden briefly: nothing came due, nothing extra.
    c.read(appVisibleProvider.notifier).set(false);
    await t.pump(const Duration(seconds: 30));
    c.read(appVisibleProvider.notifier).set(true);
    await t.pump();
    expect(ctl.scanRequests, 4);
    ctl.close();
  });

  testWidgets('review 0.3.5 #6: hiding does not push the next scan back', (
    t,
  ) async {
    final c = await container(now: fixedNow, statsOn: false);
    addTearDown(c.dispose);
    c.listen(statsProvider, (_, _) {});
    final ctl = c.read(statsProvider.notifier);
    final visible = c.read(appVisibleProvider.notifier);
    ctl.open();
    expect(ctl.scanRequests, 1);
    // Open 4 minutes, hidden 2, shown again: overdue, scans at once.
    await t.pump(const Duration(minutes: 4));
    visible.set(false);
    await t.pump(const Duration(minutes: 2));
    expect(ctl.scanRequests, 1, reason: 'nothing while hidden');
    visible.set(true);
    await t.pump();
    expect(ctl.scanRequests, 2);
    // Hidden briefly before it is due: it still comes on time.
    await t.pump(const Duration(minutes: 3));
    visible.set(false);
    await t.pump(const Duration(seconds: 30));
    visible.set(true);
    await t.pump();
    expect(ctl.scanRequests, 2);
    await t.pump(const Duration(minutes: 1, seconds: 31));
    expect(ctl.scanRequests, 3, reason: '5 minutes after the last one');
    // Repeating the pattern cannot stop scans.
    for (var i = 0; i < 3; i++) {
      await t.pump(const Duration(minutes: 4));
      visible.set(false);
      await t.pump(const Duration(minutes: 2));
      visible.set(true);
      await t.pump();
    }
    expect(ctl.scanRequests, 6);
    ctl.close();
  });
}
