import 'models.dart';
import 'plan_rules.dart';
import 'stats/privacy.dart';

/// The part of a snapshot that may leave memory, shared by the cache file
/// and the sync payload (not exported). No text from a provider passes:
/// window ids and labels are made by [safeWindow] (a model or group name
/// it does not know becomes "기타 한도" under a hashed id), and only a
/// known plan ([planDisplayName]) is kept.

/// More windows than this per provider are neither written nor read.
const _maxWindows = 16;
const _maxText = 64;

/// [s]'s plan, `fetchedAt` and windows, sanitised, as JSON. What is
/// written passes the limits of [readSafeValues].
Map<String, Object> safeValuesJson(ProviderSnapshot s) {
  final plan = s.plan;
  return {
    if (plan != null && planDisplayName(plan) != null) 'plan': plan,
    'fetchedAt': s.fetchedAt.toIso8601String(),
    'windows': [for (final w in s.windows.take(_maxWindows)) _safe(w).toJson()],
  };
}

UsageWindow _safe(UsageWindow w) {
  final safe = safeWindow(w.id);
  return UsageWindow(
    id: safe.id,
    label: safe.label,
    duration: w.duration,
    usedPercent: w.usedPercent,
    resetAt: w.resetAt,
  );
}

typedef SafeValues = ({
  String? plan,
  DateTime fetchedAt,
  List<UsageWindow> windows,
});

/// What [safeValuesJson] wrote; null when any of it cannot be read.
SafeValues? readSafeValues(Map<String, dynamic> json) {
  final windows = json['windows'];
  final fetchedAt = DateTime.tryParse('${json['fetchedAt']}');
  final plan = json['plan'];
  if (windows is! List || fetchedAt == null) return null;
  final read = <UsageWindow>[];
  try {
    for (final w in windows.take(_maxWindows)) {
      if (w is! Map<String, dynamic>) return null;
      final window = UsageWindow.fromJson(w);
      if (window.id.length > _maxText || window.label.length > _maxText) {
        return null;
      }
      read.add(window);
    }
  } on FormatException {
    return null;
  }
  return (
    plan: plan is String && plan.length <= _maxText ? plan : null,
    fetchedAt: fetchedAt.toUtc(),
    windows: read,
  );
}
