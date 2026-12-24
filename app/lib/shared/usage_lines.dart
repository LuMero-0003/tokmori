import 'package:tokmori_core/tokmori_core.dart';

import 'mori.dart';
import 'provider_meta.dart';
import 'usage_ring.dart';

bool _readable(ProviderSnapshot s) =>
    s.status == SnapshotStatus.ok || s.status == SnapshotStatus.stale;

/// What Mori says when a provider's card is clicked: its highest window
/// ("Claude 5시간 87% 사용 · 35분 뒤 리셋"), or why there is none
/// ("Codex · 로그인이 필요해요", in the words of [copyOf]).
String providerSummary(
  ProviderId provider,
  ProviderSnapshot? snap,
  DateTime now, {
  bool showRemaining = false,
  StatusCopy? Function(ProviderSnapshot, DateTime) copyOf = statusCopy,
}) {
  final name = providerName(provider);
  if (snap == null) return '$name 사용량을 읽는 중이에요';
  if (_readable(snap) && snap.balances.isNotEmpty) {
    final amounts = [
      for (final b in snap.balances) balanceAmount(b.currency, b.total),
    ].join(' · ');
    return [
      '$name 잔액 $amounts',
      if (snap.balanceAvailable == false) '잔액이 부족해요',
      if (showsStale(snap, now)) '이전 값',
    ].join(' · ');
  }
  if (_readable(snap) && snap.windows.isNotEmpty) {
    return moriSummary({provider: snap}, now, showRemaining: showRemaining);
  }
  final copy = copyOf(snap, now);
  return copy == null ? '$name 사용량을 못 읽었어요' : '$name · ${copy.title}';
}

/// What Mori says when a widget ring is clicked: the window that ring
/// shows (its outer window, see `selectRings`), e.g. "Claude 5시간 42% 사용
/// · 2시간 10분 뒤 리셋"; like [providerSummary] when there is none.
String ringSummary(
  ProviderId provider,
  ProviderSnapshot? snap,
  DateTime now, {
  bool showRemaining = false,
}) {
  final shown = snap != null && _readable(snap)
      ? selectRings(snap.windows).outer
      : null;
  if (shown == null) {
    return providerSummary(provider, snap, now, showRemaining: showRemaining);
  }
  final line = windowLine(shown, now, showRemaining: showRemaining);
  return '${providerName(provider)} $line';
}

/// "87% 사용 · 35분 뒤 리셋" for one window.
String windowLine(UsageWindow w, DateTime now, {bool showRemaining = false}) {
  final pct = percentText(w.usedPercent, showRemaining: showRemaining);
  final left = formatCountdown(w.resetAt, now);
  return [
    '${w.label} $pct ${showRemaining ? '남음' : '사용'}',
    if (left == resetSoonText)
      '곧 리셋'
    else if (left == resetPassedText)
      left
    else if (left.isNotEmpty)
      '$left 뒤 리셋',
  ].join(' · ');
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

/// What Mori says when the widget's reset clock is clicked: one line per
/// shown provider with its soonest reset, e.g. "Claude 20분 뒤 · 03:20"
/// (the clock time only when it is today).
String resetSummary(
  List<ProviderId> providers,
  Map<ProviderId, ProviderSnapshot> snaps,
  DateTime now,
) {
  final out = <String>[];
  // A balance has no reset.
  for (final id in limitProviders(providers)) {
    final s = snaps[id];
    final name = providerName(id);
    if (s == null) {
      out.add('$name 불러오는 중');
      continue;
    }
    // Windows kept from before a failure (signed out, not installed, an
    // error) belong to a state that no longer holds: say why instead.
    DateTime? soonest;
    if (_readable(s)) {
      for (final w in s.windows) {
        final r = w.resetAt;
        if (r != null && (soonest == null || r.isBefore(soonest))) soonest = r;
      }
    }
    if (soonest == null) {
      out.add('$name ${statusCopy(s, now)?.title ?? '리셋 시각 없음'}');
      continue;
    }
    final left = formatCountdown(soonest, now);
    final clock = clockText(soonest, now);
    final line = left == resetSoonText
        ? '$name 곧 리셋'
        : left == resetPassedText
        ? '$name $left'
        : clock.contains('/')
        ? '$name $left 뒤'
        : '$name $left 뒤 · $clock';
    out.add(
      s.status == SnapshotStatus.stale && showsStale(s, now)
          ? '$line (이전 값)'
          : line,
    );
  }
  return out.isEmpty ? '켜진 서비스가 없어요' : out.join('\n');
}
