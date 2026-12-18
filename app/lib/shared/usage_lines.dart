import 'package:tokmori_core/tokmori_core.dart';

import 'mori.dart';
import 'provider_meta.dart';
import 'usage_ring.dart';

bool _readable(ProviderSnapshot s) =>
    s.status == SnapshotStatus.ok || s.status == SnapshotStatus.stale;

/// What Mori says when a provider's card is clicked: its highest window
/// ("Claude 5시간 87% 사용 · 35분 뒤 리셋"), or why there is none
/// ("Codex · 로그인이 필요해요").
String providerSummary(
  ProviderId provider,
  ProviderSnapshot? snap,
  DateTime now, {
  bool showRemaining = false,
}) {
  final name = providerName(provider);
  if (snap == null) return '$name 사용량을 읽는 중이에요';
  if (_readable(snap) && snap.windows.isNotEmpty) {
    return moriSummary({provider: snap}, now, showRemaining: showRemaining);
  }
  final copy = statusCopy(snap, now);
  return copy == null ? '$name 사용량을 못 읽었어요' : '$name · ${copy.title}';
}

/// "87% 사용 · 35분 뒤 리셋" for one window.
String windowLine(UsageWindow w, DateTime now, {bool showRemaining = false}) {
  final pct = percentText(w.usedPercent, showRemaining: showRemaining);
  final left = formatCountdown(w.resetAt, now);
  return [
    '${w.label} $pct ${showRemaining ? '남음' : '사용'}',
    if (left == '곧 갱신') '곧 리셋' else if (left.isNotEmpty) '$left 뒤 리셋',
  ].join(' · ');
}

/// The widget's hover panel for one ring: a title ("Claude · Max 5x") and
/// up to three lines (each limit window, then a status note).
(String, List<String>) ringHoverInfo(
  ProviderId provider,
  ProviderSnapshot? snap,
  DateTime now, {
  bool showRemaining = false,
}) {
  final plan = planDisplayName(snap?.plan);
  final title = plan == null
      ? providerName(provider)
      : '${providerName(provider)} · $plan';
  if (snap == null) return (title, const ['불러오는 중이에요']);
  final copy = statusCopy(snap, now);
  final rings = selectRings(snap.windows);
  final windows = [?rings.outer, ?rings.inner, ...rings.extras];
  final lines = [
    for (final w in windows) windowLine(w, now, showRemaining: showRemaining),
  ];
  final out = lines.take(copy == null ? 3 : 2).toList();
  if (copy != null) out.add(copy.title);
  return (title, out);
}

/// "14:20", or "12/24 09:00" when not today (local time).
String clockText(DateTime at, DateTime now) {
  final l = at.toLocal();
  final n = now.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final time = '${two(l.hour)}:${two(l.minute)}';
  final sameDay = l.year == n.year && l.month == n.month && l.day == n.day;
  return sameDay ? time : '${l.month}/${l.day} $time';
}

/// The widget's reset panel: one line per shown provider with the reset of
/// each of its windows, e.g. "Claude 5시간 35분 뒤 (14:20) · 주간 3일 뒤".
List<String> resetHoverLines(
  List<ProviderId> providers,
  Map<ProviderId, ProviderSnapshot> snaps,
  DateTime now,
) {
  final out = <String>[];
  for (final id in providers) {
    final s = snaps[id];
    final name = providerName(id);
    if (s == null) {
      out.add('$name 불러오는 중');
      continue;
    }
    final rings = selectRings(s.windows);
    final parts = <String>[];
    for (final w in [?rings.outer, ?rings.inner]) {
      final r = w.resetAt;
      if (r == null) continue;
      final left = formatCountdown(r, now);
      parts.add(
        left == '곧 갱신'
            ? '${w.label} 곧 리셋'
            : parts.isEmpty
            ? '${w.label} $left 뒤 (${clockText(r, now)})'
            : '${w.label} $left 뒤',
      );
    }
    if (parts.isEmpty) {
      final copy = statusCopy(s, now);
      out.add('$name ${copy?.title ?? '리셋 시각 없음'}');
    } else {
      out.add(
        '$name ${parts.join(' · ')}${_readable(s) && s.status != SnapshotStatus.ok ? ' (이전 값)' : ''}',
      );
    }
  }
  return out;
}
