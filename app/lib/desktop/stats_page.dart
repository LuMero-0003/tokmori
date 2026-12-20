import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../settings.dart';
import '../shared/motion.dart';
import '../shared/provider_meta.dart';
import '../shared/refresh_glyph.dart';
import '../shared/theme.dart';
import '../shared/tok_menu.dart';
import '../stats_state.dart';
import 'chart_tip.dart';
import 'dashboard_page.dart' show isCompact;
import 'settings_page.dart' show escBackButton;

/// Room the page's own header buttons take at the right (period switch
/// and refresh), left out of the window's drag area.
const statsActionsWidth = 236.0;

const costNote = '같은 양을 API로 썼을 때의 추정 금액이에요. 실제 청구액이 아니에요.';
const scopeNote =
    '이 PC에서 CLI·데스크톱 앱으로 쓴 양만 잡혀요. 사용률(%)은 계정 전체 기준이라 둘이 정확히 일치하지 않아요.';

// ---------------------------------------------------------------------------
// Formatting

/// 950, 12.4K, 41.2M, 2.2B.
String formatTokens(int n) {
  String f(double v, String unit) =>
      '${v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1)}$unit';
  if (n < 1000) return '$n';
  if (n < 1000000) return f(n / 1e3, 'K');
  if (n < 1000000000) return f(n / 1e6, 'M');
  return f(n / 1e9, 'B');
}

/// $1,234.56; under a cent "<$0.01"; nothing "$0".
String formatUsd(double usd) {
  if (usd <= 0) return r'$0';
  if (usd < 0.01) return r'<$0.01';
  final fixed = usd.toStringAsFixed(2);
  final dot = fixed.indexOf('.');
  final whole = fixed.substring(0, dot);
  final buf = StringBuffer();
  for (var i = 0; i < whole.length; i++) {
    if (i > 0 && (whole.length - i) % 3 == 0) buf.write(',');
    buf.write(whole[i]);
  }
  return '\$$buf${fixed.substring(dot)}';
}

const _weekdays = ['월', '화', '수', '목', '금', '토', '일'];

String weekdayKo(DateTime t) => _weekdays[t.toLocal().weekday - 1];

/// "수 15:20" in local time.
String shortTime(DateTime t) {
  final l = t.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${weekdayKo(l)} ${two(l.hour)}:${two(l.minute)}';
}

/// "1시간 20분", "35분", "1분 미만".
String formatEta(Duration d) {
  final m = d.inMinutes;
  if (m < 1) return '1분 미만';
  final h = m ~/ 60;
  final rest = m % 60;
  if (h == 0) return '$rest분';
  return rest == 0 ? '$h시간' : '$h시간 $rest분';
}

String limitSummaryLine(LimitTrend t) {
  final max = t.maxPercent;
  final top = max == null
      ? '최고 -'
      : '최고 ${max.round()}% (${shortTime(t.maxAt!)})';
  return '$top · 80% 넘은 횟수 ${t.over80} · 한도 도달 ${t.at100}';
}

String forecastLine(Forecast f) =>
    '${f.label}: 이 속도가 이어지면 리셋 전에 한도에 닿을 수 있어요 (약 ${formatEta(f.eta)} 뒤)';

/// A cost: "단가 없음" when nothing in it has a price, "· 일부 제외" when
/// some of it has none.
String costText(CostSum c) {
  if (c.usd == 0 && c.hasUnpriced) return '단가 없음';
  final usd = formatUsd(c.usd);
  return c.hasUnpriced ? '$usd · 일부 제외' : usd;
}

/// What an empty section says: failed, still reading, or [none].
String emptyText(StatsData d, String none) {
  if (d.loaded) return none;
  if (d.failed) return '기록을 읽지 못했어요';
  return '기록을 읽는 중이에요';
}

String filterLabel(RankFilter f) => switch (f) {
  RankFilter.both => 'Claude + Codex',
  RankFilter.claude => 'Claude',
  RankFilter.codex => 'Codex',
};

// ---------------------------------------------------------------------------
// Page

/// Usage statistics (design 2026-12-19): limit trend, projects and models,
/// hour of day pattern. Reads the logs while it is open (see
/// [StatsController]).
class StatsPage extends ConsumerStatefulWidget {
  const StatsPage({
    super.key,
    this.bottom,
    this.captionRightInset = 0,
    this.onOpenSettings,
  });

  /// Ctrl+, opens the settings over this page.
  final VoidCallback? onOpenSettings;

  /// Mori, as on the dashboard; null when Mori is off.
  final Widget Function(double height)? bottom;

  /// Room for the window buttons drawn over the page.
  final double captionRightInset;

  @override
  ConsumerState<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends ConsumerState<StatsPage> {
  late final StatsController _controller;
  final _scroll = ScrollController();
  StatsPeriod _period = StatsPeriod.week;
  ProviderId? _trendProvider;
  RankBy _rankBy = RankBy.project;
  RankFilter _filter = RankFilter.both;

  bool _opened = false;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(statsProvider.notifier);
    // After the first frame: starting a scan changes the provider, which
    // must not happen while the tree builds.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _opened = true;
      _controller.open();
    });
  }

  @override
  void dispose() {
    if (_opened) _controller.close();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final settings = ref.watch(settingsProvider);
    final data = ref.watch(statsProvider);
    final now = ref.watch(nowProvider);
    final compact = isCompact(MediaQuery.sizeOf(context));
    final bottomHeight = widget.bottom == null ? 16.0 : (compact ? 64.0 : 88.0);
    // A balance (DeepSeek) has no usage to chart.
    final services = limitProviders(settings.visibleProviders);
    final trendProvider =
        _trendProvider != null && services.contains(_trendProvider)
        ? _trendProvider!
        : (services.isEmpty ? ProviderId.claude : services.first);
    final range = periodRange(_period, now);
    final pad = compact ? 16.0 : 20.0;
    final StatsView view = (
      period: _period,
      trend: trendProvider,
      rankBy: _rankBy,
      filter: _filter,
    );
    final summaryState = ref.watch(statsSummaryProvider(view));
    final summary = summaryState.value;

    final Widget body;
    if (!settings.statsEnabled) {
      body = _Empty('통계가 꺼져 있어요. 설정에서 켤 수 있어요.');
    } else {
      body = Scrollbar(
        controller: _scroll,
        child: ListView(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(pad, 8, pad, 12),
          children: [
            if (data.scanning && !data.loaded) const _ScanProgress(),
            for (final note in [
              if (data.failed) '기록을 읽지 못했어요. 잠시 뒤 다시 읽어요.',
              if (data.historyFailed) '사용률 기록을 읽지 못했어요.',
              if (summaryState.hasError) '통계를 계산하지 못했어요.',
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(note, style: _mutedStyle(palette)),
              ),
            _TrendSection(
              provider: trendProvider,
              services: services,
              onProvider: (p) => setState(() => _trendProvider = p),
              data: data,
              summary: summary,
              forecast: ref.watch(statsForecastProvider(trendProvider)),
              period: _period,
              range: range,
            ),
            const SizedBox(height: 12),
            _RankSection(
              data: data,
              summary: summary,
              by: _rankBy,
              filter: _filter,
              onBy: (b) => setState(() => _rankBy = b),
              onFilter: (f) => setState(() => _filter = f),
            ),
            const SizedBox(height: 12),
            _PatternSection(data: data, summary: summary, filter: _filter),
            const SizedBox(height: 12),
            _Footnotes(
              palette: palette,
              deepseek: settings.enabled.contains(ProviderId.deepseek),
              openCode: settings.enabled.contains(ProviderId.opencodeGo),
            ),
          ],
        ),
      );
    }

    final rescan = settings.statsEnabled
        ? () => unawaited(_controller.scan())
        : null;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f5, includeRepeats: false):
            ?rescan,
        if (widget.onOpenSettings != null)
          const SingleActivator(
            LogicalKeyboardKey.comma,
            control: true,
            includeRepeats: false,
          ): widget.onOpenSettings!,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            leading: escBackButton(context),
            title: Text(
              '통계',
              style: TextStyle(
                fontSize: 22,
                height: 28 / 22,
                fontWeight: FontWeight.w800,
                color: palette.text,
              ),
            ),
            backgroundColor: palette.background,
            surfaceTintColor: Colors.transparent,
            actionsPadding: EdgeInsets.only(right: widget.captionRightInset),
            actions: [
              SizedBox(
                width: statsActionsWidth,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: SegmentedButton<StatsPeriod>(
                          showSelectedIcon: false,
                          style: const ButtonStyle(
                            visualDensity: VisualDensity.compact,
                          ),
                          segments: const [
                            ButtonSegment(
                              value: StatsPeriod.today,
                              label: Text('오늘'),
                            ),
                            ButtonSegment(
                              value: StatsPeriod.week,
                              label: Text('7일'),
                            ),
                            ButtonSegment(
                              value: StatsPeriod.month,
                              label: Text('30일'),
                            ),
                          ],
                          selected: {_period},
                          onSelectionChanged: (v) =>
                              setState(() => _period = v.first),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: data.scanning ? '기록 읽는 중' : '다시 읽기 (F5)',
                      onPressed: rescan,
                      icon: RefreshGlyph(
                        busy: data.scanning,
                        color: palette.text,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: body),
              SizedBox(
                height: bottomHeight,
                child: widget.bottom == null
                    ? null
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                        child: RepaintBoundary(
                          child: widget.bottom!(bottomHeight - 8),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Building blocks

TextStyle _titleStyle(TokPalette p) => TextStyle(
  fontSize: 16,
  height: 22 / 16,
  fontWeight: FontWeight.w800,
  color: p.text,
);

TextStyle _bodyStyle(TokPalette p) => TextStyle(
  fontSize: 13,
  height: 18 / 13,
  fontWeight: FontWeight.w600,
  color: p.text,
);

TextStyle _mutedStyle(TokPalette p) => TextStyle(
  fontSize: 12,
  height: 16 / 12,
  fontWeight: FontWeight.w600,
  color: p.mutedText,
);

class _Card extends StatelessWidget {
  const _Card({required this.title, this.trailing, required this.child});

  final String title;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.cardOutline),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, style: _titleStyle(palette)),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }
}

/// Empty part of a section (or page), at least [height] tall.
class _Empty extends StatelessWidget {
  const _Empty(this.text, {this.height = 120});
  final String text;
  final double height;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Center(
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            height: 20 / 14,
            fontWeight: FontWeight.w600,
            color: palette.mutedText,
          ),
        ),
      ),
    );
  }
}

class _ScanProgress extends ConsumerWidget {
  const _ScanProgress();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = TokPalette.of(context);
    final (done, total) = ref.watch(statsProgressProvider);
    final f = total == 0 ? null : done / total;
    final pct = f == null ? '' : ' ${(f * 100).floor()}%';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('처음이라 기록을 읽는 중이에요$pct', style: _bodyStyle(palette)),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: f,
              minHeight: 6,
              color: TokColors.accent,
              backgroundColor: palette.track,
            ),
          ),
        ],
      ),
    );
  }
}

/// A small "Label ▾" button that opens a [showTokMenu] under itself.
class _Picker<T> extends StatelessWidget {
  const _Picker({
    required this.label,
    required this.items,
    required this.onSelected,
  });

  final String label;
  final List<TokMenuItem<T>> items;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return TextButton(
      style: TextButton.styleFrom(
        foregroundColor: palette.text,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      onPressed: () async {
        final box = context.findRenderObject()! as RenderBox;
        final at = box.localToGlobal(Offset(0, box.size.height));
        final v = await showTokMenu<T>(
          context: context,
          position: at,
          items: items,
        );
        if (v != null) onSelected(v);
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: _bodyStyle(palette)),
          const SizedBox(width: 2),
          Icon(Icons.expand_more_rounded, size: 18, color: palette.mutedText),
        ],
      ),
    );
  }
}

/// 0 -> 1 once, when a chart first appears; at once under reduced motion.
/// Later data changes do not replay it.
class _Reveal extends StatelessWidget {
  const _Reveal({required this.builder});
  final Widget Function(double t) builder;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: Motion.of(context, Motion.fill),
    curve: Motion.enter,
    builder: (context, t, _) => builder(t),
  );
}

// ---------------------------------------------------------------------------
// 1. Limit trend

class _TrendSection extends StatelessWidget {
  const _TrendSection({
    required this.provider,
    required this.services,
    required this.onProvider,
    required this.data,
    required this.summary,
    required this.forecast,
    required this.period,
    required this.range,
  });

  final ProviderId provider;
  final List<ProviderId> services;
  final ValueChanged<ProviderId> onProvider;
  final StatsData data;
  final StatsSummary? summary;

  /// Up to date on every clock tick (the summary is not).
  final Forecast? forecast;
  final StatsPeriod period;
  final ({DateTime start, DateTime end}) range;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final trend = summary?.trend ?? const LimitTrend(series: []);
    final forecast = this.forecast;
    final cost = data.loaded ? summary?.trendCost : null;
    final (:axis, :since) = trendAxisFor(period, range, summary?.historyStart);
    final scaler = MediaQuery.textScalerOf(context);

    return _Card(
      title: '한도 여유 추이',
      trailing: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (services.length > 1)
            _Picker<ProviderId>(
              label: providerName(provider),
              items: [
                for (final id in services)
                  TokMenuItem(value: id, label: providerName(id)),
              ],
              onSelected: onProvider,
            )
          else
            Text(providerName(provider), style: _bodyStyle(palette)),
          if (cost != null)
            Tooltip(
              message: costNote,
              child: Text(
                '이 기간 환산 ${costText(cost)}',
                style: _bodyStyle(palette),
              ),
            ),
        ],
      ),
      child: trend.isEmpty
          ? const _Empty('기록을 모으는 중이에요\n앱이 켜져 있는 동안 사용률을 모아요', height: 180)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _Legend(series: trend.series)),
                    if (since != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: Text(
                          sinceLabel(since),
                          style: _mutedStyle(palette),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Semantics(
                  label: '한도 사용률 그래프. ${limitSummaryLine(trend)}',
                  child: ChartTip(
                    data: (trend, axis.start, axis.end),
                    hitTest: TrendHitTester(trend.series, axis, scaler).hit,
                    child: _Reveal(
                      builder: (t) => CustomPaint(
                        size: const Size.fromHeight(180),
                        painter: TrendPainter(
                          series: trend.series,
                          axis: axis,
                          palette: palette,
                          reveal: t,
                          textScaler: scaler,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(limitSummaryLine(trend), style: _bodyStyle(palette)),
                if (forecast != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    forecastLine(forecast),
                    style: _bodyStyle(palette).copyWith(color: palette.link),
                  ),
                ],
              ],
            ),
    );
  }
}

/// A window's line: the 5 hour line thin, the weekly one thick, the
/// monthly one thicker, per-model windows dashed. Colour comes from the
/// value, as on the rings.
({double width, bool dashed}) strokeFor(String window) => window == '5h'
    ? (width: 2.0, dashed: false)
    : window.contains(':')
    ? (width: 2.0, dashed: true)
    : window == '30d'
    ? (width: 5.0, dashed: false)
    : (width: 3.5, dashed: false);

class _Legend extends StatelessWidget {
  const _Legend({required this.series});
  final List<TrendSeries> series;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    return Wrap(
      spacing: 14,
      runSpacing: 4,
      children: [
        for (final s in series)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CustomPaint(
                  size: const Size(22, 10),
                  painter: _LegendStroke(
                    strokeFor(s.window),
                    palette.mutedText,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    s.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _mutedStyle(palette),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _LegendStroke extends CustomPainter {
  _LegendStroke(this.stroke, this.color);
  final ({double width, bool dashed}) stroke;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = stroke.width
      ..strokeCap = StrokeCap.round;
    final y = size.height / 2;
    if (stroke.dashed) {
      canvas.drawLine(Offset(1, y), Offset(8, y), paint);
      canvas.drawLine(Offset(14, y), Offset(size.width - 1, y), paint);
    } else {
      canvas.drawLine(Offset(1, y), Offset(size.width - 1, y), paint);
    }
  }

  @override
  bool shouldRepaint(_LegendStroke old) =>
      old.stroke != stroke || old.color != color;
}

typedef TrendAxis = ({
  DateTime start,
  DateTime end,
  List<(DateTime, String)> ticks,
});

/// The chart's time span and labels: today by 6 hours, 7 days by weekday
/// (centred on each day), 30 days by date every 5 days. Local calendar
/// days, so a DST change keeps the labels on midnight.
TrendAxis axisFor(StatsPeriod period, DateTime start) {
  final s = start.toLocal();
  DateTime day(int d, [int h = 0]) => DateTime(s.year, s.month, s.day + d, h);
  return switch (period) {
    StatsPeriod.today => (
      start: day(0),
      end: day(1),
      ticks: [for (var h = 0; h < 24; h += 6) (day(0, h), '$h시')],
    ),
    StatsPeriod.week => (
      start: day(0),
      end: day(7),
      ticks: [for (var d = 0; d < 7; d++) (day(d, 12), weekdayKo(day(d)))],
    ),
    StatsPeriod.month => (
      start: day(0),
      end: day(30),
      ticks: [
        for (var d = 0; d < 30; d += 5)
          (day(d), '${day(d).month}/${day(d).day}'),
      ],
    ),
  };
}

/// "12월 19일부터 기록".
String sinceLabel(DateTime t) {
  final l = t.toLocal();
  return '${l.month}월 ${l.day}일부터 기록';
}

/// The chart's span: the period's, or while the history is younger than
/// the period, from its first sample (at least the last 6 hours) to now,
/// so a few hours of records do not shrink to a sliver at the right edge.
/// [since] is the first sample when the span was shortened.
({TrendAxis axis, DateTime? since}) trendAxisFor(
  StatsPeriod period,
  ({DateTime start, DateTime end}) range,
  DateTime? first,
) {
  final full = axisFor(period, range.start);
  if (first == null || !first.isAfter(range.start)) {
    return (axis: full, since: null);
  }
  final end = range.end.toLocal();
  DateTime hour(DateTime t) => DateTime(t.year, t.month, t.day, t.hour);
  var start = hour(first.toLocal());
  final latest = hour(end.subtract(const Duration(hours: 6)));
  if (start.isAfter(latest)) start = latest;
  if (!start.isAfter(full.start)) return (axis: full, since: null);
  final hours = end.difference(start).inMinutes / 60;
  final List<(DateTime, String)> ticks;
  if (hours <= 48) {
    final step = [
      1,
      2,
      3,
      6,
      12,
    ].firstWhere((h) => hours / h <= 8, orElse: () => 12);
    ticks = [];
    var t = DateTime(start.year, start.month, start.day, start.hour);
    while (t.hour % step != 0) {
      t = DateTime(t.year, t.month, t.day, t.hour + 1);
    }
    for (
      ;
      !t.isAfter(end);
      t = DateTime(t.year, t.month, t.day, t.hour + step)
    ) {
      ticks.add((t, '${t.hour}시'));
    }
  } else {
    // Noon of every day, or every few days so there are at most 7; the
    // weekday up to a week, the date beyond. Only inside the span (no tick
    // for a noon still to come).
    final days = (hours / 24).ceil();
    final step = (days / 7).ceil();
    final week = days <= 7;
    ticks = [];
    for (
      var d = DateTime(start.year, start.month, start.day, 12);
      !d.isAfter(end);
      d = DateTime(d.year, d.month, d.day + 1, 12)
    ) {
      if (d.isBefore(start)) continue;
      if (ticks.isNotEmpty &&
          DateTime(d.year, d.month, d.day)
                      .difference(
                        DateTime(
                          ticks.first.$1.year,
                          ticks.first.$1.month,
                          ticks.first.$1.day,
                        ),
                      )
                      .inDays %
                  step !=
              0) {
        continue;
      }
      ticks.add((d, week ? weekdayKo(d) : '${d.month}/${d.day}'));
    }
  }
  return (axis: (start: start, end: end, ticks: ticks), since: first);
}

TextPainter _chartText(String s, TextScaler scaler, [Color? color]) =>
    TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();

/// Where [TrendPainter] draws the lines inside [size].
Rect trendPlot(Size size, TextScaler scaler) {
  final left = _chartText('100%', scaler).width + 6;
  final right = _chartText('경고선', scaler).width + 6;
  final axisH = _chartText('월', scaler).height + 4;
  return Rect.fromLTRB(left, 6, size.width - right, size.height - axisH);
}

/// The samples nearest the pointer in time: when, and each window's value
/// then. Built once per chart data: every series' points are kept in time
/// order, so a hover is a binary search per series; the plot rect is kept
/// while the size stays, and the result while the nearest sample does.
class TrendHitTester {
  TrendHitTester(List<TrendSeries> series, this.axis, this.scaler)
    : _series = [
        for (final s in series)
          (
            label: s.label,
            points: [for (final seg in s.segments) ...seg]
              ..sort((a, b) => a.time.compareTo(b.time)),
          ),
      ];

  final TrendAxis axis;
  final TextScaler scaler;
  final List<({String label, List<TrendPoint> points})> _series;

  Size? _size;
  Rect _plot = Rect.zero;
  DateTime? _lastTime;
  ChartHit? _last;

  static const _near = Duration(minutes: 20);

  /// Index of the point of [points] nearest [t]; -1 when empty.
  static int _nearest(List<TrendPoint> points, DateTime t) {
    if (points.isEmpty) return -1;
    var lo = 0, hi = points.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (points[mid].time.isBefore(t)) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == points.length) return lo - 1;
    if (lo == 0) return 0;
    final before = t.difference(points[lo - 1].time);
    final after = points[lo].time.difference(t);
    return before <= after ? lo - 1 : lo;
  }

  ChartHit? hit(Size size, Offset at, {double reach = 24}) {
    if (size != _size) {
      _size = size;
      _plot = trendPlot(size, scaler);
      _lastTime = null;
    }
    final plot = _plot;
    if (plot.width <= 0 || !plot.inflate(reach).contains(at)) return null;
    final spanMs = axis.end.difference(axis.start).inMilliseconds;
    if (spanMs <= 0) return null;
    double x(DateTime t) =>
        plot.left +
        plot.width * (t.difference(axis.start).inMilliseconds / spanMs);
    double y(double pct) => plot.bottom - plot.height * (pct / 100);
    final pointer = axis.start.add(
      Duration(
        milliseconds: ((at.dx - plot.left) / plot.width * spanMs).round(),
      ),
    );
    TrendPoint? best;
    var bestDx = reach;
    for (final s in _series) {
      final i = _nearest(s.points, pointer);
      if (i < 0) continue;
      final dx = (x(s.points[i].time) - at.dx).abs();
      if (dx < bestDx) {
        bestDx = dx;
        best = s.points[i];
      }
    }
    if (best == null) return null;
    if (best.time == _lastTime) return _last;
    final lines = [shortTime(best.time)];
    var top = best.percent;
    for (final s in _series) {
      final i = _nearest(s.points, best.time);
      if (i < 0) continue;
      final p = s.points[i];
      if (p.time.difference(best.time).abs() > _near) continue;
      lines.add('${s.label} ${p.percent.round()}%');
      top = math.max(top, p.percent);
    }
    _lastTime = best.time;
    return _last = (
      anchor: Rect.fromCenter(
        center: Offset(x(best.time), y(top)),
        width: 8,
        height: 8,
      ),
      text: lines.join('\n'),
    );
  }
}

class TrendPainter extends CustomPainter {
  /// Paints so far (debug builds; tests count repaints).
  static int debugPaints = 0;

  TrendPainter({
    required this.series,
    required this.axis,
    required this.palette,
    required this.reveal,
    required this.textScaler,
  });

  final List<TrendSeries> series;
  final TrendAxis axis;
  final TokPalette palette;
  final double reveal;
  final TextScaler textScaler;

  TextPainter _text(String s) => TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: palette.mutedText,
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    assert(() {
      debugPaints++;
      return true;
    }());
    final plot = trendPlot(size, textScaler);
    if (plot.width <= 0 || plot.height <= 0) return;
    final span = axis.end.difference(axis.start).inSeconds.toDouble();
    double x(DateTime t) =>
        plot.left + plot.width * (t.difference(axis.start).inSeconds / span);
    double y(double pct) => plot.bottom - plot.height * (pct / 100);

    canvas.drawLine(
      plot.bottomLeft,
      plot.bottomRight,
      Paint()
        ..color = palette.divider
        ..strokeWidth = 1,
    );
    for (final (pct, label, color) in [
      (100.0, '한도', TokColors.red),
      (80.0, '경고선', TokColors.yellow),
    ]) {
      final yy = y(pct);
      final guide = Paint()
        ..color = color.withValues(alpha: 0.8)
        ..strokeWidth = 1;
      for (var xx = plot.left; xx < plot.right; xx += 8) {
        canvas.drawLine(
          Offset(xx, yy),
          Offset(math.min(xx + 4, plot.right), yy),
          guide,
        );
      }
      final l = _text('${pct.round()}%');
      l.paint(canvas, Offset(0, yy - l.height / 2));
      final r = _text(label);
      r.paint(canvas, Offset(plot.right + 6, yy - r.height / 2));
    }
    for (final (t, label) in axis.ticks) {
      final tp = _text(label);
      final cx = x(t) - tp.width / 2;
      tp.paint(
        canvas,
        Offset(cx.clamp(plot.left, plot.right - tp.width), plot.bottom + 4),
      );
    }

    // Lines, drawn up to the reveal point.
    canvas.save();
    canvas.clipRect(
      Rect.fromLTRB(0, 0, plot.left + plot.width * reveal + 4, size.height),
    );
    for (final s in series) {
      final stroke = strokeFor(s.window);
      for (final seg in s.segments) {
        if (seg.length == 1) {
          final p = seg.single;
          canvas.drawCircle(
            Offset(x(p.time), y(p.percent)),
            stroke.width,
            Paint()..color = _colorFor(p.percent),
          );
          continue;
        }
        for (var i = 1; i < seg.length; i++) {
          final a = seg[i - 1];
          final b = seg[i];
          final paint = Paint()
            ..color = _colorFor(math.max(a.percent, b.percent))
            ..strokeWidth = stroke.width
            ..strokeCap = StrokeCap.round;
          final pa = Offset(x(a.time), y(a.percent));
          final pb = Offset(x(b.time), y(b.percent));
          if (stroke.dashed) {
            _dashed(canvas, pa, pb, paint);
          } else {
            canvas.drawLine(pa, pb, paint);
          }
        }
      }
    }
    canvas.restore();
  }

  static Color _colorFor(double pct) =>
      colorForLevel(levelFor(pct, stale: false));

  static void _dashed(Canvas canvas, Offset a, Offset b, Paint paint) {
    final d = b - a;
    final len = d.distance;
    if (len == 0) return;
    final unit = d / len;
    for (var t = 0.0; t < len; t += 9) {
      canvas.drawLine(a + unit * t, a + unit * math.min(t + 5, len), paint);
    }
  }

  @override
  bool shouldRepaint(TrendPainter old) =>
      old.series != series ||
      old.axis != axis ||
      old.palette != palette ||
      old.reveal != reveal ||
      old.textScaler != textScaler;
}

// ---------------------------------------------------------------------------
// 2. Projects and models

class _RankSection extends StatelessWidget {
  const _RankSection({
    required this.data,
    required this.summary,
    required this.by,
    required this.filter,
    required this.onBy,
    required this.onFilter,
  });

  final StatsData data;
  final StatsSummary? summary;
  final RankBy by;
  final RankFilter filter;
  final ValueChanged<RankBy> onBy;
  final ValueChanged<RankFilter> onFilter;

  static const shown = 8;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final rows = summary?.rows ?? const <UsageRow>[];
    final top = rows.take(shown).toList();
    final rest = rows.skip(shown).toList();
    final maxTokens = rows.isEmpty ? 1 : math.max(1, rows.first.tokens.total);
    final unpriced = rows.any((r) => r.cost.hasUnpriced);

    return _Card(
      title: '프로젝트·모델별 사용량',
      trailing: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SegmentedButton<RankBy>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: const [
              ButtonSegment(value: RankBy.project, label: Text('프로젝트')),
              ButtonSegment(value: RankBy.model, label: Text('모델')),
            ],
            selected: {by},
            onSelectionChanged: (v) => onBy(v.first),
          ),
          _Picker<RankFilter>(
            label: filterLabel(filter),
            items: [
              for (final f in RankFilter.values)
                TokMenuItem(value: f, label: filterLabel(f)),
            ],
            onSelected: onFilter,
          ),
        ],
      ),
      child: rows.isEmpty
          ? _Empty(emptyText(data, '이 기간에 쓴 기록이 없어요'))
          : _Reveal(
              builder: (t) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final r in top)
                    _BarRow(row: r, fraction: t * r.tokens.total / maxTokens),
                  if (rest.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '그 외 ${rest.length}개 · '
                        '${formatTokens(rest.fold(0, (a, r) => a + r.tokens.total))} 토큰 · '
                        '${costText(rest.fold(CostSum.zero, (a, r) => a + r.cost))}',
                        style: _mutedStyle(palette),
                      ),
                    ),
                  if (unpriced)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '단가 없는 모델은 환산 금액에서 빠졌어요.',
                        style: _mutedStyle(palette),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

class _BarRow extends StatelessWidget {
  const _BarRow({required this.row, required this.fraction});
  final UsageRow row;
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final name = row.label.isEmpty ? '(폴더 없음)' : row.label;
    final label = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _bodyStyle(palette),
    );
    final noPrice = row.cost.hasUnpriced && row.cost.usd == 0;
    return Tooltip(
      message: barTipText(name, row),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            SizedBox(width: 132, child: label),
            const SizedBox(width: 8),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: SizedBox(
                  height: 12,
                  child: Stack(
                    children: [
                      Positioned.fill(child: ColoredBox(color: palette.track)),
                      FractionallySizedBox(
                        widthFactor: fraction.clamp(0.0, 1.0),
                        heightFactor: 1,
                        child: const ColoredBox(color: TokColors.accent),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              '${formatTokens(row.tokens.total)} 토큰',
              style: _bodyStyle(palette),
            ),
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 76),
              child: Text(
                costText(row.cost),
                textAlign: TextAlign.right,
                maxLines: 1,
                softWrap: false,
                style: noPrice ? _mutedStyle(palette) : _bodyStyle(palette),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A bar's tooltip: name, tokens by kind and the cost.
String barTipText(String name, UsageRow row) {
  final t = row.tokens;
  return [
    name,
    '입력 ${formatTokens(t.input)} · 출력 ${formatTokens(t.output)}',
    '캐시 읽기 ${formatTokens(t.cacheRead)} · '
        '캐시 쓰기 ${formatTokens(t.cacheWrite + t.cacheWrite1h)}',
    '환산 ${costText(row.cost)}',
  ].join('\n');
}

// ---------------------------------------------------------------------------
// 3. Hour of day pattern

class _PatternSection extends StatelessWidget {
  const _PatternSection({
    required this.data,
    required this.summary,
    required this.filter,
  });

  final StatsData data;
  final StatsSummary? summary;
  final RankFilter filter;

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final grid = summary?.pattern;
    final empty = grid == null || grid.every((r) => r.every((v) => v == 0));
    return _Card(
      title: '사용 시간대 패턴',
      trailing: Text(
        '최근 4주 · ${filterLabel(filter)}',
        style: _mutedStyle(palette),
      ),
      child: empty
          ? _Empty(emptyText(data, '최근 4주에 쓴 기록이 없어요'))
          : Semantics(
              label: '요일과 시간대별 토큰 사용량. 색이 진할수록 많이 썼어요.',
              child: ChartTip(
                data: grid,
                hitTest: (size, at) =>
                    heatmapHit(grid, summary!.patternCost, size, scaler, at),
                child: _Reveal(
                  builder: (t) => CustomPaint(
                    size: Size.fromHeight(7 * 18 + 22 * scaler.scale(1)),
                    painter: HeatmapPainter(
                      grid: grid,
                      palette: palette,
                      reveal: t,
                      textScaler: scaler,
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// Where [HeatmapPainter] puts the cells inside [size].
({double left, double top, double cellW, double cellH}) heatmapCells(
  Size size,
  TextScaler scaler,
) {
  final memo = _cellsMemo;
  if (memo != null && memo.size == size && memo.scaler == scaler) {
    return memo.cells;
  }
  final cells = _heatmapCells(size, scaler);
  _cellsMemo = (size: size, scaler: scaler, cells: cells);
  return cells;
}

({
  Size size,
  TextScaler scaler,
  ({double left, double top, double cellW, double cellH}) cells,
})?
_cellsMemo;

({double left, double top, double cellW, double cellH}) _heatmapCells(
  Size size,
  TextScaler scaler,
) {
  final left = _chartText('월', scaler).width + 8;
  final top = _chartText('0', scaler).height + 6;
  return (
    left: left,
    top: top,
    cellW: (size.width - left) / 24,
    cellH: (size.height - top) / 7,
  );
}

/// The cell under the pointer: weekday, hour, tokens and cost.
ChartHit? heatmapHit(
  List<List<int>> grid,
  List<List<CostSum>> cost,
  Size size,
  TextScaler scaler,
  Offset at,
) {
  final c = heatmapCells(size, scaler);
  if (c.cellW <= 2 || c.cellH <= 2) return null;
  final h = ((at.dx - c.left) / c.cellW).floor();
  final d = ((at.dy - c.top) / c.cellH).floor();
  if (h < 0 || h > 23 || d < 0 || d > 6) return null;
  final tokens = grid[d][h];
  final text = tokens == 0
      ? '${_weekdays[d]}요일 $h시 · 사용 없음'
      : '${_weekdays[d]}요일 $h시\n'
            '${formatTokens(tokens)} 토큰 · ${costText(cost[d][h])}';
  return (
    anchor: Rect.fromLTWH(
      c.left + h * c.cellW,
      c.top + d * c.cellH,
      c.cellW,
      c.cellH,
    ),
    text: text,
  );
}

class HeatmapPainter extends CustomPainter {
  /// Paints so far (debug builds; tests count repaints).
  static int debugPaints = 0;

  HeatmapPainter({
    required this.grid,
    required this.palette,
    required this.reveal,
    required this.textScaler,
  });

  final List<List<int>> grid;
  final TokPalette palette;
  final double reveal;
  final TextScaler textScaler;

  TextPainter _text(String s) => TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: palette.mutedText,
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    assert(() {
      debugPaints++;
      return true;
    }());
    final cells = heatmapCells(size, textScaler);
    final labelW = cells.left;
    final top = cells.top;
    final cellW = cells.cellW;
    final cellH = cells.cellH;
    if (cellW <= 2 || cellH <= 2) return;
    var max = 1;
    for (final r in grid) {
      for (final v in r) {
        if (v > max) max = v;
      }
    }
    for (var h = 0; h < 24; h += 3) {
      _text('$h').paint(canvas, Offset(labelW + h * cellW + 1, 0));
    }
    for (var d = 0; d < 7; d++) {
      final tp = _text(_weekdays[d]);
      tp.paint(canvas, Offset(0, top + d * cellH + (cellH - tp.height) / 2));
      for (var h = 0; h < 24; h++) {
        final v = grid[d][h];
        // Square root, so light use still shows next to a busy hour.
        final f = v == 0 ? 0.0 : math.sqrt(v / max) * reveal;
        final color = v == 0
            ? palette.track
            : Color.lerp(
                TokColors.accent.withValues(alpha: 0.18),
                TokColors.accent,
                f,
              )!;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              labelW + h * cellW + 1,
              top + d * cellH + 1,
              cellW - 2,
              cellH - 2,
            ),
            const Radius.circular(3),
          ),
          Paint()..color = color,
        );
      }
    }
  }

  @override
  bool shouldRepaint(HeatmapPainter old) =>
      old.grid != grid ||
      old.palette != palette ||
      old.reveal != reveal ||
      old.textScaler != textScaler;
}

// ---------------------------------------------------------------------------

class _Footnotes extends StatelessWidget {
  const _Footnotes({
    required this.palette,
    this.deepseek = false,
    this.openCode = false,
  });
  final TokPalette palette;

  /// DeepSeek is on: say why it is missing.
  final bool deepseek;

  /// OpenCode Go is on: say why it has no token figures.
  final bool openCode;

  @override
  Widget build(BuildContext context) {
    final asOf = defaultPriceTable.asOf;
    String two(int v) => v.toString().padLeft(2, '0');
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '환산 금액(USD): $costNote '
            '단가 기준일 ${asOf.year}-${two(asOf.month)}-${two(asOf.day)}.',
            style: _mutedStyle(palette),
          ),
          const SizedBox(height: 4),
          Text(scopeNote, style: _mutedStyle(palette)),
          const SizedBox(height: 4),
          Text(
            '${providerName(ProviderId.antigravity)}는 PC에 토큰 기록이 남지 않아 한도 추이에만 나와요.',
            style: _mutedStyle(palette),
          ),
          if (deepseek) ...[
            const SizedBox(height: 4),
            Text('DeepSeek은 잔액만 보여 통계에 나오지 않아요.', style: _mutedStyle(palette)),
          ],
          if (openCode) ...[
            const SizedBox(height: 4),
            Text(
              'OpenCode Go는 토큰 기록을 읽지 않아 한도 추이에만 나와요.',
              style: _mutedStyle(palette),
            ),
          ],
        ],
      ),
    );
  }
}
