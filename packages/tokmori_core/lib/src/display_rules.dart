import 'models.dart';

/// Which windows go on the card's rings.
class RingSelection {
  /// Shortest unscoped window; without any, the fullest scoped one (see
  /// [selectRings]).
  final UsageWindow? outer;

  /// Longest unscoped window, when there are at least two.
  final UsageWindow? inner;

  /// Everything else, in input order. Scoped windows (id contains `:`)
  /// always land here.
  final List<UsageWindow> extras;

  const RingSelection({this.outer, this.inner, this.extras = const []});
}

/// Among windows whose id has no `:`, ordered by `duration` (unknown
/// durations last, keeping input order): outer = the shortest, inner = the
/// next one. Extras: the remaining unscoped windows in that order, then
/// the scoped ones (`7d:fable`) in input order.
///
/// Only scoped windows (a provider that reports per-model limits alone):
/// the one with the highest `usedPercent` (the first on a tie) is the
/// outer ring, with its own label ("주간 · Fable"), and the others are
/// extras in input order. So any snapshot with windows has an outer ring.
RingSelection selectRings(List<UsageWindow> windows) {
  final unscoped = [
    for (var i = 0; i < windows.length; i++)
      if (!windows[i].id.contains(':')) (i, windows[i]),
  ];
  unscoped.sort((a, b) {
    final da = a.$2.duration;
    final db = b.$2.duration;
    if (da != null && db != null && da != db) return da.compareTo(db);
    if (da == null && db != null) return 1;
    if (da != null && db == null) return -1;
    return a.$1.compareTo(b.$1);
  });
  final ordered = [for (final e in unscoped) e.$2];
  if (ordered.isEmpty && windows.isNotEmpty) {
    var top = windows.first;
    for (final w in windows.skip(1)) {
      if (w.usedPercent > top.usedPercent) top = w;
    }
    return RingSelection(
      outer: top,
      extras: [
        for (final w in windows)
          if (!identical(w, top)) w,
      ],
    );
  }
  return RingSelection(
    outer: ordered.firstOrNull,
    inner: ordered.length < 2 ? null : ordered[1],
    extras: [
      ...ordered.skip(2),
      for (final w in windows)
        if (w.id.contains(':')) w,
    ],
  );
}

/// [s] failed its latest collection for a passing reason but its values
/// are recent enough to show as current at [now] (until its `graceUntil`,
/// which the poller sets).
bool inGrace(ProviderSnapshot s, DateTime now) {
  final until = s.graceUntil;
  return s.status != SnapshotStatus.ok &&
      s.hasValues &&
      until != null &&
      now.isBefore(until);
}

/// [s]'s values show as old (grey, "이전 값") at [now].
bool showsStale(ProviderSnapshot s, DateTime now) =>
    s.status != SnapshotStatus.ok && !inGrace(s, now);

/// Mori's stage from the highest `usedPercent` across readable snapshots
/// (status ok or stale). Nothing readable -> calm.
MoriStage moriStageFor(Iterable<ProviderSnapshot> visible) {
  double? max;
  for (final s in visible) {
    if (s.status != SnapshotStatus.ok && s.status != SnapshotStatus.stale) {
      continue;
    }
    for (final w in s.windows) {
      if (max == null || w.usedPercent > max) max = w.usedPercent;
    }
  }
  if (max == null || max < 50) return MoriStage.calm;
  if (max < 80) return MoriStage.puffed;
  if (max < 100) return MoriStage.bursting;
  return MoriStage.asleep;
}

UsageLevel levelFor(double usedPercent, {required bool stale}) {
  if (stale) return UsageLevel.stale;
  if (usedPercent < 50) return UsageLevel.low;
  if (usedPercent < 80) return UsageLevel.mid;
  return UsageLevel.high;
}

/// A reset time that has passed: the value waits for the next refresh.
const resetPassedText = '갱신 대기';

/// A reset under a minute ahead.
const resetSoonText = '곧 갱신';

/// "2시간 10분", "35분", "3일 4시간", [resetSoonText] (under a minute),
/// [resetPassedText] (passed), "" when [resetAt] is null. Every reset text
/// (card, widget, Mori) is built from this. Never negative.
String formatCountdown(DateTime? resetAt, DateTime now) {
  if (resetAt == null) return '';
  if (!resetAt.isAfter(now)) return resetPassedText;
  final left = resetAt.difference(now);
  if (left < const Duration(minutes: 1)) return resetSoonText;
  final days = left.inDays;
  final hours = left.inHours % 24;
  final minutes = left.inMinutes % 60;
  if (days > 0) return hours > 0 ? '$days일 $hours시간' : '$days일';
  if (left.inHours > 0) {
    return minutes > 0 ? '${left.inHours}시간 $minutes분' : '${left.inHours}시간';
  }
  return '$minutes분';
}

const _weekdays = ['월요일', '화요일', '수요일', '목요일', '금요일', '토요일', '일요일'];

/// When [at] is, in local time: "오늘 18:35", "내일 09:00", "월요일 09:00"
/// (within the next week) or "12/26 09:00".
String resetClockLabel(DateTime at, DateTime now) {
  final l = at.toLocal();
  final n = now.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final time = '${two(l.hour)}:${two(l.minute)}';
  // Calendar days apart, counted on dates (not hours), so midnight and a
  // daylight saving change do not shift it.
  final days = DateTime.utc(
    l.year,
    l.month,
    l.day,
  ).difference(DateTime.utc(n.year, n.month, n.day)).inDays;
  if (days == 0) return '오늘 $time';
  if (days == 1) return '내일 $time';
  if (days > 1 && days < 7) return '${_weekdays[l.weekday - 1]} $time';
  return '${l.month}/${l.day} $time';
}
