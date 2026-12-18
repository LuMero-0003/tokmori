/// Shared parsing helpers for collectors.
double? asPercent(Object? v) {
  if (v is num && v.isFinite) return v.toDouble();
  return null;
}

DateTime? asDateTime(Object? v) {
  if (v is! String) return null;
  return DateTime.tryParse(v)?.toUtc();
}

Map<String, dynamic>? asMap(Object? v) => v is Map<String, dynamic> ? v : null;
