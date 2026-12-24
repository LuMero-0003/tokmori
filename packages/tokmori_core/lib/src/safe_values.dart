import 'models.dart';
import 'plan_rules.dart';
import 'stats/privacy.dart';

/// The part of a snapshot that may leave memory, shared by the cache file
/// and the sync payload (not exported). No text from a provider passes, in
/// either direction: window ids are made canonical ([_canonicalIds]),
/// labels are made here from the id, and only a known plan
/// ([canonicalPlan]) is kept.

/// More windows than this per provider are neither written nor read.
const _maxWindows = 16;
const _maxText = 64;
const _maxDuration = Duration(days: 366);

/// [s]'s plan, `fetchedAt` and windows, sanitised, as JSON. What is
/// written passes [readSafeValues].
Map<String, Object> safeValuesJson({
  required String? plan,
  required DateTime fetchedAt,
  required List<UsageWindow> windows,
}) => {
  'plan': ?canonicalPlan(plan),
  'fetchedAt': fetchedAt.toUtc().toIso8601String(),
  'windows': [for (final w in safeWindows(windows, fetchedAt)) w.toJson()],
};

/// [windows], had at [fetchedAt], under canonical ids and labels made from
/// them. One that would repeat an id is left out, a length or reset time
/// out of range is dropped.
List<UsageWindow> safeWindows(List<UsageWindow> windows, DateTime fetchedAt) {
  final ids = _canonicalIds(windows.map((w) => w.id));
  final seen = <String>{};
  return [
    for (final (i, w) in windows.indexed)
      if (seen.length < _maxWindows && seen.add(ids[i]))
        UsageWindow(
          id: ids[i],
          label: _labelOf(ids[i]),
          duration: _saneDuration(w.duration) ? w.duration : null,
          usedPercent: w.usedPercent,
          resetAt: _saneReset(w.resetAt, fetchedAt) ? w.resetAt : null,
        ),
  ];
}

typedef SafeValues = ({
  String? plan,
  DateTime fetchedAt,
  List<UsageWindow> windows,
});

/// What [safeValuesJson] wrote; null when any of it is malformed or out of
/// range. Written labels are not looked at.
SafeValues? readSafeValues(Map<String, dynamic> json) {
  final windows = json['windows'];
  final fetchedAt = readTime(json['fetchedAt']);
  final plan = json['plan'];
  if (windows is! List || windows.length > _maxWindows) return null;
  if (fetchedAt == null || plan is! String?) return null;
  final read = <UsageWindow>[];
  for (final w in windows) {
    final window = _window(w);
    if (window == null) return null;
    final reset = window.resetAt;
    if (reset != null && !_saneReset(reset, fetchedAt)) return null;
    read.add(window);
  }
  final safe = safeWindows(read, fetchedAt);
  // The same window twice.
  if (safe.length != read.length) return null;
  return (plan: canonicalPlan(plan), fetchedAt: fetchedAt, windows: safe);
}

UsageWindow? _window(Object? json) {
  if (json is! Map<String, dynamic>) return null;
  final id = json['id'];
  final percent = json['usedPercent'];
  final seconds = json['durationSeconds'];
  final reset = json['resetAt'];
  if (id is! String || id.isEmpty || id.length > _maxText) return null;
  // Also false for infinity and NaN.
  if (percent is! num || !(percent >= 0 && percent <= 100)) return null;
  if (seconds is! int?) return null;
  if (seconds != null && (seconds < 1 || seconds > _maxDuration.inSeconds)) {
    return null;
  }
  final resetAt = readTime(reset);
  if (reset != null && resetAt == null) return null;
  return UsageWindow(
    id: id,
    label: '',
    duration: seconds == null ? null : Duration(seconds: seconds),
    usedPercent: percent.toDouble(),
    resetAt: resetAt,
  );
}

bool _saneDuration(Duration? d) =>
    d != null && d >= const Duration(seconds: 1) && d <= _maxDuration;

/// Within a year or so of when it was reported.
bool _saneReset(DateTime? t, DateTime fetchedAt) =>
    t != null && t.difference(fetchedAt).abs() <= const Duration(days: 400);

bool _saneTime(DateTime t) => t.isAfter(_earliest) && t.isBefore(_latest);

final _earliest = DateTime.utc(2024);
final _latest = DateTime.utc(2100);

final _time = RegExp(
  r'^\d{4}-(\d\d)-(\d\d)T([01]\d|2[0-3]):[0-5]\d:[0-5]\d(\.\d{1,6})?Z$',
);

/// A UTC time as `toIso8601String` writes it, within this century's sane
/// years; null for anything else (a value that is no string is never
/// turned into one: it may be nested without end).
DateTime? readTime(Object? v) {
  if (v is! String || v.length > 32) return null;
  final m = _time.firstMatch(v);
  if (m == null) return null;
  final t = DateTime.tryParse(v);
  // `DateTime` rolls a 45th of the month over into the next.
  if (t == null || t.month != int.parse(m[1]!) || t.day != int.parse(m[2]!)) {
    return null;
  }
  return _saneTime(t) ? t : null;
}

final _base = RegExp(r'^([1-9]\d{0,2}h|7d|30d)$');

/// The ids [ids] are stored under: a known window with a model name of a
/// known form keeps its id; an unknown window or scope becomes `x1`, `x2`…
/// by order of appearance, so nothing of its name is left. Canonical ids
/// stay as they are.
List<String> _canonicalIds(Iterable<String> ids) {
  final unknown = <String, int>{};
  String opaque(String name) =>
      'x${unknown.putIfAbsent(name, () => unknown.length + 1)}';
  return [
    for (final id in ids)
      switch (id.split(':')) {
        [final base] => _baseOf(base) ?? opaque(id),
        [final base, final scope] when _baseOf(base) != null =>
          '${_baseOf(base)}:${isModelScope(scope) ? scope : opaque(scope)}',
        _ => opaque(id),
      },
  ];
}

String? _baseOf(String base) =>
    base == 'weekly' ? '7d' : (_base.hasMatch(base) ? base : null);

/// The label of a canonical [id]. [safeWindow] knows the same names and
/// calls everything else "기타 한도".
String _labelOf(String id) => safeWindow(id).label;
