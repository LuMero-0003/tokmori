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
      final next = DateTime.utc(2026, 12, 1, 10);
      expect(
        limitForecast(
          [s(2, 99), s(20, 1, reset: next), s(30, 2, reset: next)],
          ProviderId.claude,
          now,
        ),
        isNull,
      );
    });
  });

  group('token queries', () {
    String hour(int d, int h) => localHourKey(DateTime(2026, 12, d, h).toUtc());
    final buckets = {
      BucketKey(
        hour(1, 9),
        ProviderId.claude,
        'claude-opus-5-5',
        r'C:\w\alpha',
        PriceVariant.standard,
      ): const TokenCounts(
        input: 1000000,
      ),
      BucketKey(
        hour(1, 10),
        ProviderId.claude,
        'claude-opus-5-5',
        r'c:\W\Alpha\',
        PriceVariant.standard,
      ): const TokenCounts(
        output: 1000000,
      ),
      BucketKey(
        hour(2, 10),
        ProviderId.codex,
        'codex-auto-review',
        r'C:\w\beta',
        PriceVariant.standard,
      ): const TokenCounts(
        input: 500,
      ),
      BucketKey(
        hour(2, 11),
        ProviderId.codex,
        'gpt-6-sol',
        '',
        PriceVariant.standard,
      ): const TokenCounts(
        input: 1000000,
      ),
      BucketKey(
        hour(20, 11),
        ProviderId.codex,
        'gpt-6-sol',
        r'C:\w\old',
        PriceVariant.standard,
      ): const TokenCounts(
        input: 1,
      ),
    };
    final from = DateTime(2026, 12, 1);
    final to = DateTime(2026, 12, 2, 23);

    test('projects merge folder spellings and rank by tokens', () {
      final rows = rankUsage(
        buckets,
        defaultPriceTable,
        RankBy.project,
        from,
        to,
      );
      expect(rows.map((r) => r.label), ['alpha', '', 'beta']);
      expect(rows.first.tokens.total, 2000000);
      expect(rows.first.cost.usd, closeTo(4 + 20, 1e-9));
      expect(rows.first.detail, r'C:\w\alpha');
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

    test('hourly pattern covers the last 4 weeks by weekday', () {
      final g = hourlyPattern(buckets, DateTime(2026, 12, 20, 12));
      // 2026-12-01 is a Tuesday.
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
  });

  test('projectName shows the last folder', () {
    expect(projectName(r'C:\1. Proj\tokmori'), 'tokmori');
    expect(projectName('/home/u/app/'), 'app');
    expect(projectName(r'D:\'), r'D:\');
    expect(projectName(''), '');
  });

  test('periods start at local midnight', () {
    final now = DateTime(2026, 12, 19, 15, 30);
    expect(periodRange(StatsPeriod.today, now).start, DateTime(2026, 12, 19));
    expect(periodRange(StatsPeriod.week, now).start, DateTime(2026, 12, 13));
    expect(periodRange(StatsPeriod.month, now).start, DateTime(2026, 11, 20));
    expect(periodRange(StatsPeriod.week, now).end, now);
  });
}
