import 'dart:math' as math;

import '../models.dart';
import 'price_table.dart';
import 'privacy.dart';
import 'token_counts.dart';
import 'token_store.dart';
import 'usage_history.dart';

enum StatsPeriod { today, week, month }

/// Local [start, end) of [period] ending at [now] (local): today from
/// midnight, 7 and 30 days counting today.
({DateTime start, DateTime end}) periodRange(StatsPeriod period, DateTime now) {
  final l = now.toLocal();
  final days = switch (period) {
    StatsPeriod.today => 0,
    StatsPeriod.week => 6,
    StatsPeriod.month => 29,
  };
  // Calendar arithmetic, so a DST change in between still lands on midnight.
  return (start: DateTime(l.year, l.month, l.day - days), end: l);
}

class TrendPoint {
  /// UTC.
  final DateTime time;
  final double percent;
  const TrendPoint(this.time, this.percent);
}

/// One limit window's line; a new segment starts after a gap (app off).
class TrendSeries {
  final String window;
  final String label;
  final List<List<TrendPoint>> segments;
  const TrendSeries(this.window, this.label, this.segments);
}

class LimitTrend {
  final List<TrendSeries> series;

  /// Highest value in the period and when; null without samples.
  final double? maxPercent;
  final DateTime? maxAt;
  final String? maxLabel;

  /// Times a window went from under 80% to 80% or more.
  final int over80;

  /// Times a window reached 100%.
  final int at100;

  const LimitTrend({
    required this.series,
    this.maxPercent,
    this.maxAt,
    this.maxLabel,
    this.over80 = 0,
    this.at100 = 0,
  });

  bool get isEmpty => series.isEmpty;
}

/// Lines sampled further apart than this are not joined.
const trendGap = Duration(minutes: 35);

/// [provider]'s limit windows between [start] and [end]. The sample just
/// before [start] is used to tell whether the first one in the period
/// crossed a threshold. A sample taken after the previous one's reset time
/// belongs to a new window: reaching 80% or 100% there counts again.
LimitTrend limitTrend(
  List<UsageSample> samples,
  ProviderId provider,
  DateTime start,
  DateTime end, {
  Duration gap = trendGap,
}) {
  final s = start.toUtc();
  final e = end.toUtc();
  final byWindow = <String, List<UsageSample>>{};
  final before = <String, UsageSample>{};
  for (final x in samples) {
    if (x.provider != provider) continue;
    if (x.time.isBefore(s)) {
      final b = before[x.window];
      if (b == null || x.time.isAfter(b.time)) before[x.window] = x;
      continue;
    }
    if (x.time.isAfter(e)) continue;
    (byWindow[x.window] ??= []).add(x);
  }
  final series = <TrendSeries>[];
  double? maxPct;
  DateTime? maxAt;
  String? maxLabel;
  var over80 = 0;
  var at100 = 0;
  final ids = byWindow.keys.toList()..sort(_windowOrder);
  for (final id in ids) {
    final list = byWindow[id]!..sort((a, b) => a.time.compareTo(b.time));
    final segments = <List<TrendPoint>>[];
    var prev = before[id];
    for (final x in list) {
      final joined =
          prev != null &&
          !prev.time.isBefore(s) &&
          x.time.difference(prev.time) <= gap;
      if (!joined || segments.isEmpty) segments.add([]);
      segments.last.add(TrendPoint(x.time, x.percent));
      final reset = prev?.resetAt;
      final newWindow = reset != null && !x.time.isBefore(reset);
      final p = newWindow ? null : prev?.percent;
      if (x.percent >= 80 && (p == null || p < 80)) over80++;
      if (x.percent >= 100 && (p == null || p < 100)) at100++;
      if (maxPct == null || x.percent > maxPct) {
        maxPct = x.percent;
        maxAt = x.time;
        maxLabel = x.label;
      }
      prev = x;
    }
    series.add(TrendSeries(id, list.last.label, segments));
  }
  return LimitTrend(
    series: series,
    maxPercent: maxPct,
    maxAt: maxAt,
    maxLabel: maxLabel,
    over80: over80,
    at100: at100,
  );
}

/// "5h" first, then "7d", "30d", then scoped windows by name.
int _windowOrder(String a, String b) {
  int rank(String id) => switch (id) {
    '5h' => 0,
    '7d' => 1,
    '30d' => 2,
    _ => id.contains(':') ? 4 : 3,
  };
  final r = rank(a).compareTo(rank(b));
  return r != 0 ? r : a.compareTo(b);
}

class Forecast {
  final String window;
  final String label;

  /// Time until 100% at the recent rate.
  final Duration eta;
  const Forecast(this.window, this.label, this.eta);
}

/// Reset times this close count as the same window (Codex derives them
/// from "seconds left", which wobble a little).
const _sameReset = Duration(minutes: 5);

/// How long a limit window lasts, from its id ("5h", "24h", "7d", "30d",
/// `7d:<model>`); null when the id does not say. "30d" (a billing month)
/// is taken as 30 days.
Duration? windowLength(String id) {
  final base = id.split(':').first;
  if (base == '7d') return const Duration(days: 7);
  if (base == '30d') return const Duration(days: 30);
  final h = RegExp(r'^(\d{1,3})h$').firstMatch(base);
  return h == null ? null : Duration(hours: int.parse(h.group(1)!));
}

/// When a current window of [provider] would reach 100% before it resets
/// if use went on at its pace: the soonest such window.
///
/// The pace is the rise over the last [span] before [now], but at most
/// twice the window's average so far (its use since it started, at 0%,
/// over the time since then). A short burst therefore does not predict
/// running out unless the whole window has been busy; a recent slowdown
/// counts as it is. A window whose length is unknown uses the recent pace.
///
/// Needs a fresh sample (within [fresh]) and at least [minSamples] samples
/// of the same window (same reset time) in the span, [minSpan] apart.
Forecast? limitForecast(
  List<UsageSample> samples,
  ProviderId provider,
  DateTime now, {
  Duration span = const Duration(minutes: 30),
  Duration minSpan = const Duration(minutes: 20),
  int minSamples = 3,
  Duration fresh = const Duration(minutes: 20),
}) {
  final n = now.toUtc();
  final from = n.subtract(span);
  final byWindow = <String, List<UsageSample>>{};
  for (final x in samples) {
    if (x.provider != provider || x.time.isAfter(n)) continue;
    if (x.time.isBefore(from)) continue;
    (byWindow[x.window] ??= []).add(x);
  }
  Forecast? best;
  for (final list in byWindow.values) {
    list.sort((a, b) => a.time.compareTo(b.time));
    final last = list.last;
    final reset = last.resetAt;
    if (reset == null || !reset.isAfter(n)) continue;
    if (n.difference(last.time) > fresh || last.percent >= 100) continue;
    final window = list
        .where(
          (x) =>
              x.resetAt != null &&
              x.resetAt!.difference(reset).abs() <= _sameReset,
        )
        .toList();
    if (window.length < minSamples) continue;
    final first = window.first;
    final dt = last.time.difference(first.time);
    if (dt < minSpan) continue;
    final rise = last.percent - first.percent;
    if (rise <= 0) continue;
    var perSecond = rise / dt.inSeconds;
    final length = windowLength(last.window);
    if (length != null) {
      final elapsed = last.time.difference(reset.subtract(length)).inSeconds;
      if (elapsed > 0) {
        perSecond = math.min(perSecond, 2 * last.percent / elapsed);
      }
    }
    var eta =
        Duration(seconds: ((100 - last.percent) / perSecond).ceil()) -
        n.difference(last.time);
    if (eta.isNegative) eta = Duration.zero;
    if (!n.add(eta).isBefore(reset)) continue;
    final f = Forecast(last.window, last.label, eta);
    if (best == null || f.eta < best.eta) best = f;
  }
  return best;
}

/// What a project is called on screen: its folder name; when another
/// project in [ids] has the same name, the folder above in brackets, or a
/// number when that does not tell them apart (or may not be shown).
Map<String, String> projectLabels(
  Map<String, ProjectInfo> projects,
  Iterable<String> ids,
) {
  final out = <String, String>{};
  final byLeaf = <String, List<String>>{};
  for (final id in ids) {
    final leaf = id.isEmpty ? '' : (projects[id]?.leaf ?? projectPlaceholder);
    (byLeaf[leaf.toLowerCase()] ??= []).add(id);
    out[id] = leaf;
  }
  for (final same in byLeaf.values) {
    if (same.length < 2) continue;
    same.sort();
    final parents = [for (final id in same) projects[id]?.parent];
    final distinct =
        parents.every((p) => p != null) &&
        parents.map((p) => p!.toLowerCase()).toSet().length == parents.length;
    for (var i = 0; i < same.length; i++) {
      final leaf = out[same[i]]!;
      out[same[i]] = distinct ? '$leaf (${parents[i]})' : '$leaf (${i + 1})';
    }
  }
  return out;
}

class UsageRow {
  /// Project name or model id.
  final String label;
  final ProviderId? provider;
  final TokenCounts tokens;
  final CostSum cost;
  const UsageRow({
    required this.label,
    this.provider,
    required this.tokens,
    required this.cost,
  });
}

enum RankBy { project, model }

/// Whether a bucket's hour overlaps [start, end].
bool Function(BucketKey) _inRange(DateTime start, DateTime end) {
  final e = end.toUtc();
  // The hour ends after [start]: it began later than an hour before it.
  final from = start.toUtc().subtract(const Duration(hours: 1));
  return (k) {
    final t = k.utc;
    return t.isBefore(e) && t.isAfter(from);
  };
}

/// Token totals between [start] and [end] per project or model, most
/// tokens first.
List<UsageRow> rankUsage(
  Map<BucketKey, TokenCounts> buckets,
  PriceTable prices,
  RankBy by,
  DateTime start,
  DateTime end, {
  Map<String, ProjectInfo> projects = const {},
  Set<ProviderId>? providers,
}) {
  final tokens = <String, TokenCounts>{};
  final cost = <String, CostSum>{};
  final model = <String, String>{};
  final provider = <String, ProviderId>{};
  final inRange = _inRange(start, end);
  buckets.forEach((k, v) {
    if (providers != null && !providers.contains(k.provider)) return;
    if (!inRange(k)) return;
    final key = by == RankBy.project
        ? k.project
        : '${k.provider.name}|${k.model}';
    tokens[key] = (tokens[key] ?? TokenCounts.zero) + v;
    cost[key] =
        (cost[key] ?? CostSum.zero) +
        prices.cost(k.provider, k.model, k.variant, v);
    if (by == RankBy.model) {
      model[key] = k.model;
      provider[key] = k.provider;
    }
  });
  final labels = by == RankBy.project
      ? projectLabels(projects, tokens.keys)
      : model;
  final rows = [
    for (final key in tokens.keys)
      UsageRow(
        label: labels[key]!,
        provider: provider[key],
        tokens: tokens[key]!,
        cost: cost[key]!,
      ),
  ];
  rows.sort((a, b) => b.tokens.total.compareTo(a.tokens.total));
  return rows;
}

/// Estimated cost of everything between [start] and [end].
CostSum periodCost(
  Map<BucketKey, TokenCounts> buckets,
  PriceTable prices,
  DateTime start,
  DateTime end, {
  Set<ProviderId>? providers,
}) {
  var sum = CostSum.zero;
  final inRange = _inRange(start, end);
  buckets.forEach((k, v) {
    if (providers != null && !providers.contains(k.provider)) return;
    if (!inRange(k)) return;
    sum += prices.cost(k.provider, k.model, k.variant, v);
  });
  return sum;
}

/// Total tokens per weekday (0 = Monday) and local hour over the 28 days
/// ending today, in the current time zone.
List<List<int>> hourlyPattern(
  Map<BucketKey, TokenCounts> buckets,
  DateTime now, {
  Set<ProviderId>? providers,
  int days = 28,
}) {
  final grid = List.generate(7, (_) => List.filled(24, 0));
  _eachPatternBucket(buckets, now, providers, days, (d, h, _, v) {
    grid[d][h] += v.total;
  });
  return grid;
}

/// Calls [each] with the weekday (0 = Monday) and local hour of every
/// bucket of [providers] in the [days] days ending today. Only those
/// buckets' times are converted to local time.
void _eachPatternBucket(
  Map<BucketKey, TokenCounts> buckets,
  DateTime now,
  Set<ProviderId>? providers,
  int days,
  void Function(int weekday, int hour, BucketKey k, TokenCounts v) each,
) {
  final l = now.toLocal();
  final first = DateTime(l.year, l.month, l.day - (days - 1));
  final end = DateTime(l.year, l.month, l.day + 1);
  buckets.forEach((k, v) {
    if (providers != null && !providers.contains(k.provider)) return;
    final u = k.utc;
    if (u.isBefore(first) || !u.isBefore(end)) return;
    final t = u.toLocal();
    each(t.weekday - 1, t.hour, k, v);
  });
}

/// [hourlyPattern] and [hourlyCost] in one pass.
(List<List<int>>, List<List<CostSum>>) hourlyPatternAndCost(
  Map<BucketKey, TokenCounts> buckets,
  PriceTable prices,
  DateTime now, {
  Set<ProviderId>? providers,
  int days = 28,
}) {
  final tokens = List.generate(7, (_) => List.filled(24, 0));
  final cost = List.generate(7, (_) => List.filled(24, CostSum.zero));
  _eachPatternBucket(buckets, now, providers, days, (d, h, k, v) {
    tokens[d][h] += v.total;
    cost[d][h] += prices.cost(k.provider, k.model, k.variant, v);
  });
  return (tokens, cost);
}

/// Estimated cost per weekday and local hour, over the same days as
/// [hourlyPattern].
List<List<CostSum>> hourlyCost(
  Map<BucketKey, TokenCounts> buckets,
  PriceTable prices,
  DateTime now, {
  Set<ProviderId>? providers,
  int days = 28,
}) {
  final grid = List.generate(7, (_) => List.filled(24, CostSum.zero));
  _eachPatternBucket(buckets, now, providers, days, (d, h, k, v) {
    grid[d][h] += prices.cost(k.provider, k.model, k.variant, v);
  });
  return grid;
}

/// The earliest usage sample of [provider] (UTC); null without any.
DateTime? historyStart(List<UsageSample> samples, ProviderId provider) {
  DateTime? first;
  for (final x in samples) {
    if (x.provider != provider) continue;
    if (first == null || x.time.isBefore(first)) first = x.time;
  }
  return first;
}

/// Everything one view of the statistics page shows, worked out in one
/// go (off the UI thread).
class StatsSummary {
  final LimitTrend trend;
  final Forecast? forecast;

  /// Estimated cost of the trend's provider in the period; null for a
  /// provider without token logs.
  final CostSum? trendCost;
  final List<UsageRow> rows;
  final List<List<int>> pattern;
  final List<List<CostSum>> patternCost;

  /// When the trend provider's usage history begins (UTC).
  final DateTime? historyStart;

  const StatsSummary({
    required this.trend,
    required this.forecast,
    required this.trendCost,
    required this.rows,
    required this.pattern,
    required this.patternCost,
    this.historyStart,
  });
}

StatsSummary summarize({
  required Map<BucketKey, TokenCounts> buckets,
  required Map<String, ProjectInfo> projects,
  required List<UsageSample> samples,
  required PriceTable prices,
  required StatsPeriod period,
  required ProviderId trendProvider,
  required RankBy rankBy,
  required Set<ProviderId> rankProviders,
  required DateTime now,
}) {
  final range = periodRange(period, now);
  final (pattern, patternCost) = hourlyPatternAndCost(
    buckets,
    prices,
    now,
    providers: rankProviders,
  );
  return StatsSummary(
    trend: limitTrend(samples, trendProvider, range.start, range.end),
    forecast: limitForecast(samples, trendProvider, now),
    trendCost: trendProvider == ProviderId.antigravity
        ? null
        : periodCost(
            buckets,
            prices,
            range.start,
            range.end,
            providers: {trendProvider},
          ),
    rows: rankUsage(
      buckets,
      prices,
      rankBy,
      range.start,
      range.end,
      projects: projects,
      providers: rankProviders,
    ),
    pattern: pattern,
    patternCost: patternCost,
    historyStart: historyStart(samples, trendProvider),
  );
}
