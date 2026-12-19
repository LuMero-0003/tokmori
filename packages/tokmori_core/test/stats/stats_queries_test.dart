import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

UsageSample s(
  int minute,
  double pct, {
  String w = '5h',
  DateTime? reset,
  ProviderId provider = ProviderId.claude,
}) => UsageSample(
  time: DateTime.utc(2026, 12, 1).add(Duration(minutes: minute)),
  provider: provider,
  window: w,
  label: w == '5h' ? '5시간' : '주간',
  percent: pct,
  resetAt: reset ?? DateTime.utc(2026, 12, 1, 5),
);

void main() {
  final day = DateTime.utc(2026, 12, 1);
  final end = day.add(const Duration(hours: 23));

  group('limitTrend', () {
    test('splits lines at gaps and orders 5h before weekly', () {
      final t = limitTrend(
        [
          s(0, 10, w: '7d'),
          s(0, 10), s(10, 20), s(20, 30),
          s(120, 5), s(130, 6), // app was off in between
          s(10, 50, provider: ProviderId.codex),
        ],
        ProviderId.claude,
        day,
        end,
      );
      expect(t.series.map((x) => x.window), ['5h', '7d']);
      expect(t.series.first.segments.map((x) => x.length), [3, 2]);
      expect(t.maxPercent, 30);
      expect(t.maxAt, day.add(const Duration(minutes: 20)));
      expect(t.maxLabel, '5시간');
    });

    test('counts crossings of 80% and 100%', () {
      final t = limitTrend(
        [
          s(0, 70),
          s(10, 85),
          s(20, 90),
          s(30, 100),
          s(40, 100),
          s(50, 10),
          s(60, 82),
        ],
        ProviderId.claude,
        day,
        end,
      );
      expect(t.over80, 2);
      expect(t.at100, 1);
    });

    test('a new window after a reset counts its own crossings', () {
      final r1 = DateTime.utc(2026, 12, 1, 1);
      final r2 = DateTime.utc(2026, 12, 1, 6);
      final t = limitTrend(
        [s(55, 100, reset: r1), s(120, 100, reset: r2)],
        ProviderId.claude,
        day,
        end,
      );
      expect(t.at100, 2);
      expect(t.over80, 2);
      // Same window, only a gap in the samples: one crossing.
      expect(
        limitTrend([s(0, 100), s(120, 100)], ProviderId.claude, day, end).at100,
        1,
      );
    });

    test('the sample before the period decides the first crossing', () {
      final before = [s(-10, 85), s(5, 90)];
      final t = limitTrend(before, ProviderId.claude, day, end);
      expect(t.over80, 0);
      expect(t.series.single.segments.single.length, 1);
      expect(
        limitTrend([s(-10, 50), s(5, 90)], ProviderId.claude, day, end).over80,
        1,
      );
    });

    test('empty without samples', () {
      final t = limitTrend([], ProviderId.claude, day, end);
      expect(t.isEmpty, isTrue);
      expect(t.maxPercent, isNull);
    });
  });

  group('limitForecast', () {
    // The fixture's 5 hour window resets at 05:00, so it started at 00:00.
    final two = day.add(const Duration(hours: 2));

    test('a burst is capped at twice the window average', () {
      // Last 25 min: 30 -> 60, 1.2%/min. Window so far: 60% in 120 min,
      // 0.5%/min, twice that 1.0%/min. 40% left at 1.0%/min: 40 min.
      final f = limitForecast(
        [s(95, 30), s(105, 45), s(120, 60)],
        ProviderId.claude,
        two,
      )!;
      expect(f.window, '5h');
      expect(f.eta, const Duration(minutes: 40));
    });

    test('needs a sample within `fresh`, on its own', () {
      // The same samples as the burst case, which shows a forecast; only
      // the freshness limit hides it (all samples still inside `span`).
      final samples = [s(95, 30), s(105, 45), s(120, 60)];
      final later = two.add(const Duration(minutes: 5));
      expect(
        limitForecast(
          samples,
          ProviderId.claude,
          later,
          span: const Duration(minutes: 40),
        ),
        isNotNull,
      );
      expect(
        limitForecast(
          samples,
          ProviderId.claude,
          later,
          span: const Duration(minutes: 40),
          fresh: const Duration(minutes: 4),
        ),
        isNull,
      );
    });

    test('a slower recent pace is used as it is', () {
      // Last 25 min: 50 -> 60, 0.4%/min (under the 1.0%/min cap): 100 min.
      final f = limitForecast(
        [s(95, 50), s(107, 55), s(120, 60)],
        ProviderId.claude,
        two,
      )!;
      expect(f.eta, const Duration(minutes: 100));
      // Slow enough that the reset comes first: nothing.
      expect(
        limitForecast(
          [s(95, 58), s(105, 59), s(120, 60)],
          ProviderId.claude,
          two,
        ),
        isNull,
      );
    });

    test('hidden when the reset comes first, it falls, or data is thin', () {
      final now = day.add(const Duration(minutes: 32));
      final soon = DateTime.utc(2026, 12, 1, 0, 40);
      expect(
        limitForecast(
          [
            s(2, 40, reset: soon),
            s(15, 55, reset: soon),
            s(30, 70, reset: soon),
          ],
          ProviderId.claude,
          now,
        ),
        isNull,
      );
      expect(
        limitForecast([s(2, 70), s(15, 60), s(30, 40)], ProviderId.claude, now),
        isNull,
      );
      // Two samples, or three within 15 minutes: too little to go on.
      expect(
        limitForecast([s(2, 40), s(30, 70)], ProviderId.claude, now),
        isNull,
      );
      expect(
        limitForecast(
          [s(15, 40), s(22, 55), s(30, 70)],
          ProviderId.claude,
          now,
        ),
        isNull,
      );
      // Stale: the app stopped polling long ago.
      expect(
        limitForecast(
          [s(2, 40), s(15, 55), s(30, 70)],
          ProviderId.claude,
          now.add(const Duration(hours: 1)),
        ),
        isNull,
      );
    });

    test('ignores samples from before the last reset', () {
      // The window resetting at 03:00 started at 22:00 the day before.
      // Before the reset 90 -> 99 would predict 100% within minutes. After
      // it: 10 -> 40 in 20 min (1.5%/min), capped at twice 40% in 152 min:
      // 60% left takes 114 min, before the reset at 03:00.
      final next = DateTime.utc(2026, 12, 1, 3);
      final f = limitForecast(
        [
          s(5, 90),
          s(9, 99),
          s(12, 10, reset: next),
          s(22, 25, reset: next),
          s(32, 40, reset: next),
        ],
        ProviderId.claude,
        day.add(const Duration(minutes: 32)),
      )!;
      expect(f.eta, const Duration(minutes: 114));
    });

    test('the 30 minutes end now, not at the last sample', () {
      final at = day.add(const Duration(minutes: 45));
      expect(
        limitForecast([s(0, 10), s(10, 30), s(30, 70)], ProviderId.claude, at),
        isNull,
      );
      expect(
        limitForecast([s(15, 40), s(25, 55), s(35, 70)], ProviderId.claude, at),
        isNotNull,
      );
    });

    test('reset times a little apart are the same window', () {
      final r1 = DateTime.utc(2026, 12, 1, 5);
      final r2 = r1.add(const Duration(seconds: 40));
      expect(
        limitForecast(
          [s(2, 40, reset: r1), s(15, 55, reset: r2), s(30, 70, reset: r2)],
          ProviderId.claude,
          day.add(const Duration(minutes: 32)),
        ),
        isNotNull,
      );
    });

    test('a window of unknown length uses the recent pace alone', () {
      final f = limitForecast(
        [
          s(95, 30, w: 'x1234abcd'),
          s(105, 45, w: 'x1234abcd'),
          s(120, 60, w: 'x1234abcd'),
        ],
        ProviderId.claude,
        two,
      )!;
      // 1.2%/min, 40% left: 33 min 20 s.
      expect(f.eta, const Duration(seconds: 2000));
    });

    test('window lengths come from the ids', () {
      expect(windowLength('5h'), const Duration(hours: 5));
      expect(windowLength('24h'), const Duration(hours: 24));
      expect(windowLength('7d'), const Duration(days: 7));
      expect(windowLength('7d:fable'), const Duration(days: 7));
      expect(windowLength('x1234abcd'), isNull);
    });
  });

  group('token queries', () {
    String hour(int d, int h) => utcHourKey(DateTime(2026, 12, d, h));
    final alpha = projectId(r'C:\w\alpha');
    final beta = projectId(r'C:\w\beta');
    final old = projectId(r'C:\w\old');
    final projects = {
      alpha: projectInfo(r'C:\w\alpha', home: r'C:\Users\u'),
      beta: projectInfo(r'C:\w\beta', home: r'C:\Users\u'),
      old: projectInfo(r'C:\w\old', home: r'C:\Users\u'),
    };
    BucketKey key(int d, int h, ProviderId p, String model, String project) =>
        BucketKey(hour(d, h), p, model, project, PriceVariant.standard);
    final buckets = {
      key(1, 9, ProviderId.claude, 'claude-opus-5-5', alpha): const TokenCounts(
        input: 1000000,
      ),
      key(1, 10, ProviderId.claude, 'claude-opus-5-5', alpha):
          const TokenCounts(output: 1000000),
      key(2, 10, ProviderId.codex, 'codex-auto-review', beta):
          const TokenCounts(input: 500),
      key(2, 11, ProviderId.codex, 'gpt-6-sol', ''): const TokenCounts(
        input: 1000000,
      ),
      key(20, 11, ProviderId.codex, 'gpt-6-sol', old): const TokenCounts(
        input: 1,
      ),
    };
    final from = DateTime(2026, 12, 1);
    final to = DateTime(2026, 12, 2, 23);

    test('projects rank by tokens under their folder names', () {
      final rows = rankUsage(
        buckets,
        defaultPriceTable,
        RankBy.project,
        from,
        to,
        projects: projects,
      );
      expect(rows.map((r) => r.label), ['alpha', '', 'beta']);
      expect(rows.first.tokens.total, 2000000);
      expect(rows.first.cost.usd, closeTo(4 + 20, 1e-9));
      expect(rows.last.cost.unpricedTokens, 500);
    });

    test('models with provider filter', () {
      final rows = rankUsage(
        buckets,
        defaultPriceTable,
        RankBy.model,
        from,
        to,
        providers: {ProviderId.codex},
      );
      expect(rows.map((r) => r.label), ['gpt-6-sol', 'codex-auto-review']);
      expect(rows.first.provider, ProviderId.codex);
      expect(rows.first.cost.usd, closeTo(2, 1e-9));
    });

    test('period cost leaves unpriced tokens out and says so', () {
      final c = periodCost(buckets, defaultPriceTable, from, to);
      expect(c.usd, closeTo(4 + 20 + 2, 1e-9));
      expect(c.unpricedTokens, 500);
      expect(
        periodCost(
          buckets,
          defaultPriceTable,
          from,
          to,
          providers: {ProviderId.claude},
        ).unpricedTokens,
        0,
      );
    });

    test('hourly pattern uses local time, last 4 weeks by weekday', () {
      final g = hourlyPattern(buckets, DateTime(2026, 12, 20, 12));
      // 2026-12-01 is a Tuesday; buckets were keyed from local hours.
      expect(g[1][9], 1000000);
      expect(g[1][10], 1000000);
      expect(g[2][11], 1000000);
      expect(g[6][11], 1); // 12-20, a Sunday
      expect(
        hourlyPattern(
          buckets,
          DateTime(2027, 1, 30),
        ).expand((r) => r).every((v) => v == 0),
        isTrue,
      );
    });

    test('hourly cost follows the pattern cells', () {
      final c = hourlyCost(
        buckets,
        defaultPriceTable,
        DateTime(2026, 12, 20, 12),
      );
      expect(c[1][9].usd, closeTo(4, 1e-9));
      expect(c[1][10].usd, closeTo(20, 1e-9));
      expect(c[2][10].unpricedTokens, 500);
      expect(c[0][0], same(CostSum.zero));
    });

    test('pattern and cost in one pass equal the two separate ones', () {
      for (final providers in [
        null,
        {ProviderId.claude},
        {ProviderId.codex},
      ]) {
        final now = DateTime(2026, 12, 20, 12);
        final (tokens, cost) = hourlyPatternAndCost(
          buckets,
          defaultPriceTable,
          now,
          providers: providers,
        );
        expect(tokens, hourlyPattern(buckets, now, providers: providers));
        final separate = hourlyCost(
          buckets,
          defaultPriceTable,
          now,
          providers: providers,
        );
        for (var d = 0; d < 7; d++) {
          for (var h = 0; h < 24; h++) {
            expect(cost[d][h].usd, separate[d][h].usd);
            expect(cost[d][h].unpricedTokens, separate[d][h].unpricedTokens);
          }
        }
      }
    });

    test('a bucket counts for a period when any of its hour is inside', () {
      final hour = DateTime.utc(2026, 12, 10, 9);
      final b = {
        BucketKey(
          utcHourKey(hour),
          ProviderId.claude,
          'claude-fable-5-2',
          '',
          PriceVariant.standard,
        ): const TokenCounts(
          input: 1000000,
        ),
      };
      CostSum at(DateTime from, DateTime to) =>
          periodCost(b, defaultPriceTable, from, to);
      const m = Duration(minutes: 1);
      // Starts in the hour's last minute: inside.
      expect(
        at(hour.add(const Duration(minutes: 59)), hour.add(m * 120)).usd,
        greaterThan(0),
      );
      // Starts exactly when the hour ends, or ends when it begins: outside.
      expect(at(hour.add(m * 60), hour.add(m * 120)).usd, 0);
      expect(at(hour.subtract(m * 60), hour).usd, 0);
      expect(at(hour.subtract(m * 60), hour.add(m)).usd, greaterThan(0));
    });

    test('history start is the first sample of the provider', () {
      expect(
        historyStart([
          s(30, 1),
          s(10, 2),
          s(5, 3, provider: ProviderId.codex),
        ], ProviderId.claude),
        day.add(const Duration(minutes: 10)),
      );
      expect(historyStart([], ProviderId.claude), isNull);
    });

    test('summarize gives one view', () {
      final v = summarize(
        buckets: buckets,
        projects: projects,
        samples: [s(0, 10)],
        prices: defaultPriceTable,
        period: StatsPeriod.month,
        trendProvider: ProviderId.codex,
        rankBy: RankBy.model,
        rankProviders: {ProviderId.codex},
        now: DateTime(2026, 12, 3),
      );
      expect(v.trendCost!.unpricedTokens, 500);
      expect(v.rows.length, 2);
      expect(v.trend.isEmpty, isTrue);
    });
  });

  group('project names', () {
    test('same folder names are told apart by the folder above', () {
      final a = projectId(r'C:\work\app');
      final b = projectId(r'D:\play\app');
      final c = projectId(r'C:\Users\kim\app');
      final d = projectId(r'E:\app');
      final infos = {
        a: projectInfo(r'C:\work\app', home: r'C:\Users\kim'),
        b: projectInfo(r'D:\play\app', home: r'C:\Users\kim'),
        c: projectInfo(r'C:\Users\kim\app', home: r'C:\Users\kim'),
        d: projectInfo(r'E:\app', home: r'C:\Users\kim'),
      };
      expect(infos[c]!.parent, isNull); // the profile folder: never kept
      expect(infos[d]!.parent, isNull); // a drive root
      expect(projectLabels(infos, [a, b]).values.toSet(), {
        'app (work)',
        'app (play)',
      });
      final four = projectLabels(infos, [a, b, c, d]).values.toSet();
      expect(four.length, 4);
      expect(four.every((l) => RegExp(r'^app \(\d\)$').hasMatch(l)), isTrue);
      expect(projectLabels(infos, [a]), {a: 'app'});
    });

    test('names that are e-mail addresses or the profile are not shown', () {
      const home = r'C:\Users\kim.minsu';
      expect(projectInfo(r'C:\x\kim@example.com', home: home).leaf, '프로젝트');
      expect(projectInfo(home, home: home).leaf, '홈 폴더');
      expect(projectInfo(r'C:\Users\kim.minsu\', home: home).leaf, '홈 폴더');
      expect(projectInfo(r'C:\kim@example.com\app', home: home).parent, isNull);
      expect(projectInfo(r'C:\1. Proj\tokmori', home: home).leaf, 'tokmori');
      expect(projectInfo('/home/u/app/', home: home).leaf, 'app');
      expect(projectInfo(r'D:\', home: home).leaf, r'D:\');
      expect(projectId(r'C:\W\Alpha\'), projectId(r'c:\w\alpha'));
    });

    test('model ids and limit windows only pass in known shapes', () {
      expect(safeModel('claude-opus-5-5'), 'claude-opus-5-5');
      expect(safeModel('gpt-5.6-sol'), 'gpt-5.6-sol');
      expect(safeModel('kim@example.com'), 'unknown');
      expect(safeModel('sk-ant key with spaces'), 'unknown');
      expect(safeModel('x' * 65), 'unknown');
      expect(safeModel(42), 'unknown');
      expect(safeWindow('5h'), (id: '5h', label: '5시간'));
      expect(safeWindow('7d'), (id: '7d', label: '주간'));
      expect(safeWindow('24h'), (id: '24h', label: '24시간'));
      expect(safeWindow('7d:fable'), (id: '7d:fable', label: '주간 · Fable'));
      expect(safeWindow('7d:gemini-pro').label, '주간 · Gemini Pro');
      final odd = safeWindow('7d:kim-team-secret');
      expect(odd.label, '주간 · 기타 한도');
      expect(odd.id, matches(RegExp(r'^7d:x[0-9a-f]{8}$')));
      expect(safeWindow('weird id').label, '기타 한도');
    });

    test('Gemini\'s weekly window is the weekly one', () {
      expect(safeWindow('weekly'), (id: '7d', label: '주간'));
      expect(safeWindow('weekly:gemini-pro'), (
        id: '7d:gemini-pro',
        label: '주간 · Gemini Pro',
      ));
    });

    test('a window id read back from the history stays the same', () {
      for (final id in [
        '5h',
        '7d',
        'weekly',
        '7d:fable',
        '7d:kim-team-secret',
        'weekly:kim-team-secret',
        'weird id',
      ]) {
        final once = safeWindow(id);
        expect(storedWindow(once.id), once, reason: id);
        expect(storedWindow(once.id, gemini: true), once, reason: id);
        expect(storedWindow(storedWindow(once.id).id), once, reason: id);
      }
      // Never trusted as is: text that is not an id made by the app.
      expect(storedWindow('kim@example.com').label, '기타 한도');
      expect(storedWindow('kim@example.com').id, matches(r'^x[0-9a-f]{8}$'));
      expect(storedWindow('secret:x0123abcd').id, matches(r'^x[0-9a-f]{8}$'));
    });

    test(
      'a provider\'s id that looks like a hashed one is not taken as one',
      () {
        // Two different windows of a provider stay two.
        final named = safeWindow('7d:weekly');
        final lookalike = safeWindow('7d:${named.id.substring(3)}');
        expect(lookalike.id, isNot(named.id));
        expect(safeWindow('x0123abcd').id, isNot('x0123abcd'));
      },
    );

    test('weekly ids hashed over and over by 0.3.1 are weekly again', () {
      // What 0.3.1 wrote for "weekly", and for that after each restart.
      String hashed(String s) =>
          'x${sha256.convert(utf8.encode(s)).toString().substring(0, 8)}';
      var id = 'weekly';
      for (var i = 0; i < 40; i++) {
        id = hashed(id);
        expect(storedWindow(id, gemini: true), (
          id: '7d',
          label: '주간',
        ), reason: '$i');
        // Only in Gemini's lines; a provider's own id never.
        expect(storedWindow(id).id, id);
        expect(safeWindow(id).id, isNot('7d'));
      }
      // Some other hashed id is left as it is.
      expect(storedWindow('x0123abcd', gemini: true), (
        id: 'x0123abcd',
        label: '기타 한도',
      ));
    });

    test('a history with rehashed Gemini weekly ids reads as one window', () {
      Object line(String w, int minute) => {
        't': '2026-12-19T10:${minute.toString().padLeft(2, '0')}:00.000Z',
        'p': 'antigravity',
        'w': w,
        'l': '기타 한도',
        'v': 3.0,
      };
      final samples = [
        UsageSample.fromJson(line('xb99a4ddb', 1))!,
        UsageSample.fromJson(line('x8850eced', 2))!,
        UsageSample.fromJson(line('weekly', 3))!,
      ];
      expect({for (final s in samples) s.window}, {'7d'});
      expect({for (final s in samples) s.label}, {'주간'});
      // The same ids in another provider's lines are that provider's own.
      final other = UsageSample.fromJson({
        ...line('xb99a4ddb', 4) as Map,
        'p': 'claude',
      })!;
      expect(other.window, 'xb99a4ddb');
    });
  });

  test('periods start at local midnight', () {
    final now = DateTime(2026, 12, 19, 15, 30);
    expect(periodRange(StatsPeriod.today, now).start, DateTime(2026, 12, 19));
    expect(periodRange(StatsPeriod.week, now).start, DateTime(2026, 12, 13));
    expect(periodRange(StatsPeriod.month, now).start, DateTime(2026, 11, 20));
    expect(periodRange(StatsPeriod.week, now).end, now);
  });
}
