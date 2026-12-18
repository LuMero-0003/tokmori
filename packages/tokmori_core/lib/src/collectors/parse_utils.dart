/// Shared parsing helpers for collectors.
///
/// A usage percent in 0..100; anything else is unreadable (null) rather
/// than clamped, so a changed response format never shows as 0 % or 100 %.
double? asPercent(Object? v) {
  if (v is num && v.isFinite && v >= 0 && v <= 100) return v.toDouble();
  return null;
}

/// A fraction in 0..1; anything else is unreadable (null).
double? asFraction(Object? v) {
  if (v is num && v.isFinite && v >= 0 && v <= 1) return v.toDouble();
  return null;
}

/// Largest absolute millisecond value [DateTime] can represent.
const _maxEpochMs = 8640000000000000;

/// UTC time from unix seconds; null when not a number or out of range.
DateTime? fromUnixSeconds(Object? v) {
  if (v is! num || !v.isFinite) return null;
  final ms = v * 1000;
  if (ms.abs() > _maxEpochMs) return null;
  return DateTime.fromMillisecondsSinceEpoch(ms.round(), isUtc: true);
}

DateTime? asDateTime(Object? v) {
  if (v is! String) return null;
  return DateTime.tryParse(v)?.toUtc();
}

Map<String, dynamic>? asMap(Object? v) => v is Map<String, dynamic> ? v : null;
