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
    final now = day.add(const Duration(minutes: 32));
    test('shown when the last 30 minutes reach 100% before reset', () {
      // 40 -> 70 in 30 min: 1%/min, 30% left -> 30 min (2 min elapsed).
      final f = limitForecast(
        [s(-20, 10), s(0, 40), s(15, 55), s(30, 70)],
        ProviderId.claude,
        now,
      )!;
      expect(f.window, '5h');
      expect(f.eta, const Duration(minutes: 28));
    });

    test('hidden when the reset comes first, it falls, or data is thin', () {
      final soon = DateTime.utc(2026, 12, 1, 0, 40);
      expect(
        limitForecast(
          [s(2, 40, reset: soon), s(30, 70, reset: soon)],
          ProviderId.claude,
          now,
        ),
        isNull,
      );
      expect(
        limitForecast([s(2, 70), s(30, 40)], ProviderId.claude, now),
        isNull,
      );
      expect(
        limitForecast([s(25, 40), s(30, 70)], ProviderId.claude, now),
        isNull,
      );
      // Stale: the app stopped polling long ago.
      expect(
        limitForecast(
          [s(2, 40), s(30, 70)],
          ProviderId.claude,
          now.add(const Duration(hours: 1)),
        ),
        isNull,
      );
    });

    test('ignores samples from before the last reset', () {
      final next = DateTime.utc(2026, 12, 1, 3);
      // Before the reset: 90 -> 99 would predict 100% within minutes.
      // After it: 10 -> 40 in 20 min (1.5%/min) reaches 100% in 40 min,
      // before the next reset. Mixing in the old samples would show a
      // drop and no forecast at all.
      final f = limitForecast(
        [s(5, 90), s(9, 99), s(12, 10, reset: next), s(32, 40, reset: next)],
        ProviderId.claude,
        day.add(const Duration(minutes: 32)),
      )!;
      expect(f.eta, const Duration(minutes: 40));
    });

    test('the 30 minutes end now, not at the last sample', () {
      // Last sample 15 minutes ago: only samples since now - 30 min count.
      final at = day.add(const Duration(minutes: 45));
      expect(
        limitForecast([s(0, 10), s(30, 70)], ProviderId.claude, at),
        isNull,
      );
      expect(
        limitForecast([s(15, 40), s(30, 70)], ProviderId.claude, at),
        isNotNull,
      );
    });

    test('reset times a little apart are the same window', () {
      final r1 = DateTime.utc(2026, 12, 1, 5);
      final r2 = r1.add(const Duration(seconds: 40));
      expect(
        limitForecast(
          [s(2, 40, reset: r1), s(30, 70, reset: r2)],
          ProviderId.claude,
          day.add(const Duration(minutes: 32)),
        ),
        isNotNull,
      );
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
  });

  test('periods start at local midnight', () {
    final now = DateTime(2026, 12, 19, 15, 30);
    expect(periodRange(StatsPeriod.today, now).start, DateTime(2026, 12, 19));
    expect(periodRange(StatsPeriod.week, now).start, DateTime(2026, 12, 13));
    expect(periodRange(StatsPeriod.month, now).start, DateTime(2026, 11, 20));
    expect(periodRange(StatsPeriod.week, now).end, now);
  });
}
