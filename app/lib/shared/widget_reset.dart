import 'package:tokmori_core/tokmori_core.dart';

/// The reset the widget shows: among reset times still ahead at [now], the
/// soonest of windows at 50 % or more, else the soonest overall (review
/// A5: one already past is never picked over them); only when every one
/// has passed, the soonest of those ("갱신 대기"). Null when no window has
/// a reset time.
({ProviderSnapshot owner, DateTime at})? widgetReset(
  Iterable<ProviderSnapshot> snaps,
  DateTime now,
) {
  ({ProviderSnapshot owner, DateTime at})? hot;
  ({ProviderSnapshot owner, DateTime at})? any;
  ({ProviderSnapshot owner, DateTime at})? past;
  bool sooner(DateTime r, ({ProviderSnapshot owner, DateTime at})? than) =>
      than == null || r.isBefore(than.at);
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok && s.status != SnapshotStatus.stale) {
      continue;
    }
    for (final w in s.windows) {
      final r = w.resetAt;
      if (r == null) continue;
      if (!r.isAfter(now)) {
        if (sooner(r, past)) past = (owner: s, at: r);
        continue;
      }
      if (sooner(r, any)) any = (owner: s, at: r);
      if (w.usedPercent >= 50 && sooner(r, hot)) hot = (owner: s, at: r);
    }
  }
  return hot ?? any ?? past;
}

/// "리셋 35분" for [widgetReset]; "" when there is none.
String widgetCountdown(Iterable<ProviderSnapshot> snaps, DateTime now) {
  final pick = widgetReset(snaps, now);
  if (pick == null) return '';
  final text = formatCountdown(pick.at, now);
  return text == resetSoonText || text == resetPassedText ? text : '리셋 $text';
}
