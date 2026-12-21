import 'package:tokmori_core/tokmori_core.dart';

import '../settings.dart';
import 'provider_meta.dart';
import 'usage_lines.dart';

const _fiveHours = Duration(hours: 5);
const _week = Duration(days: 7);

/// "5시간" / "주간": the widget's view label.
String periodLabel(WidgetPeriod p) => switch (p) {
  WidgetPeriod.fiveHour => '5시간',
  WidgetPeriod.weekly => '주간',
};

/// [w] is a limit of [p]: by its length, or (a window kept without one)
/// by its id before any scope (`5h`, `7d`, `weekly`). Other lengths (24
/// hours, a month) belong to neither.
bool inPeriod(UsageWindow w, WidgetPeriod p) {
  final d = w.duration;
  if (d != null) return d == (p == WidgetPeriod.fiveHour ? _fiveHours : _week);
  final base = w.id.split(':').first;
  return p == WidgetPeriod.fiveHour
      ? base == '5h'
      : base == '7d' || base == 'weekly';
}

/// [s] with only its windows of [p]; [s] itself when nothing is left out
/// (a balance, or every window already of [p]). Its rings then follow
/// `selectRings` within the period: the unscoped window, else the fullest
/// scoped one.
ProviderSnapshot periodView(ProviderSnapshot s, WidgetPeriod p) {
  final kept = [
    for (final w in s.windows)
      if (inPeriod(w, p)) w,
  ];
  return kept.length == s.windows.length ? s : s.copyWith(windows: kept);
}

/// What Mori says for a widget ring in the [p] view: the ring's window
/// ([ringSummary]), or that [snap] has values but none of [p].
String periodRingSummary(
  ProviderId provider,
  ProviderSnapshot? snap,
  WidgetPeriod p,
  DateTime now, {
  bool showRemaining = false,
}) {
  if (snap == null) {
    return ringSummary(provider, null, now, showRemaining: showRemaining);
  }
  final view = periodView(snap, p);
  final readable =
      snap.status == SnapshotStatus.ok || snap.status == SnapshotStatus.stale;
  if (readable && snap.windows.isNotEmpty && view.windows.isEmpty) {
    return '${providerName(provider)} ${periodLabel(p)} 한도 정보가 없어요';
  }
  return ringSummary(provider, view, now, showRemaining: showRemaining);
}
