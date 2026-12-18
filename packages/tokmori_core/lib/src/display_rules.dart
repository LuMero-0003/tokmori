import 'models.dart';

/// Which windows go on the card's rings.
class RingSelection {
  /// Shortest unscoped window.
  final UsageWindow? outer;

  /// Longest unscoped window, when there are at least two.
  final UsageWindow? inner;

  /// Everything else, in input order. Scoped windows (id contains `:`)
  /// always land here.
  final List<UsageWindow> extras;

  const RingSelection({this.outer, this.inner, this.extras = const []});
}

/// Outer = shortest `duration`, inner = longest, among windows whose id has
/// no `:`. Windows with an unknown duration sort after known ones, keeping
/// input order.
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
  final outer = unscoped.isEmpty ? null : unscoped.first.$2;
  final inner = unscoped.length < 2 ? null : unscoped.last.$2;
  final extras = [
    for (final w in windows)
      if (!identical(w, outer) && !identical(w, inner)) w,
  ];
  return RingSelection(outer: outer, inner: inner, extras: extras);
}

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

/// "2시간 10분", "35분", "3일 4시간", "곧 갱신" (past or under a minute),
/// "" when [resetAt] is null. Never negative.
String formatCountdown(DateTime? resetAt, DateTime now) {
  if (resetAt == null) return '';
  final left = resetAt.difference(now);
  if (left < const Duration(minutes: 1)) return '곧 갱신';
  final days = left.inDays;
  final hours = left.inHours % 24;
  final minutes = left.inMinutes % 60;
  if (days > 0) return hours > 0 ? '$days일 $hours시간' : '$days일';
  if (left.inHours > 0) {
    return minutes > 0 ? '${left.inHours}시간 $minutes분' : '${left.inHours}시간';
  }
  return '$minutes분';
}
