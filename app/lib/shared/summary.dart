import 'package:tokmori_core/tokmori_core.dart';

import 'provider_meta.dart';
import 'usage_ring.dart';

/// One tray tooltip line: "Claude 5시간 42% · 주간 55%", shortest window
/// first; "(오래된 값)" when the values show as old at [now] (default: the
/// current time).
String providerLine(ProviderSnapshot s, {DateTime? now}) {
  final at = now ?? DateTime.now().toUtc();
  final stale = showsStale(s, at) ? ' (오래된 값)' : '';
  if (s.balances.isNotEmpty) {
    final parts = [
      for (final b in s.balances) balanceAmount(b.currency, b.total),
    ].join(' · ');
    final low = s.balanceAvailable == false ? ' · 잔액 부족' : '';
    return '${providerName(s.provider)} $parts$low$stale';
  }
  final sel = selectRings(s.windows);
  // Every window without a scope (OpenCode: 5시간, 주간, 월간); scoped ones
  // (Claude's per-model 주간) stay in the window, except one on the outer
  // ring when there is no unscoped window.
  final parts = [
    for (final w in [sel.outer, sel.inner, ...sel.extras])
      if (w != null && (!w.id.contains(':') || identical(w, sel.outer)))
        '${w.label} ${percentText(w.usedPercent)}',
  ];
  final name = providerName(s.provider);
  if (parts.isEmpty) return '$name: ${statusText(s)}';
  return '$name ${parts.join(' · ')}$stale';
}

/// Windows cuts tray tooltips at 127 characters.
const trayTooltipMax = 127;

/// How pressing [s] is, for the tooltip's order: its highest unscoped
/// window (the outer ring's when all are scoped), a short balance as full;
/// nothing to show last.
double _urgency(ProviderSnapshot s) {
  if (s.balances.isNotEmpty) return s.balanceAvailable == false ? 100 : -1;
  var top = -1.0;
  for (final w in s.windows) {
    if (!w.id.contains(':') && w.usedPercent > top) top = w.usedPercent;
  }
  return top >= 0 ? top : selectRings(s.windows).outer?.usedPercent ?? -1;
}

/// "Claude 5시간 42%": the name and the shortest window only (and the
/// stale marker of [providerLine]).
String _shortLine(ProviderSnapshot s, DateTime now) {
  final w = s.balances.isEmpty ? selectRings(s.windows).outer : null;
  final name = providerName(s.provider);
  final stale = showsStale(s, now) ? ' (오래된 값)' : '';
  return w == null
      ? name
      : '$name ${w.label} ${percentText(w.usedPercent)}$stale';
}

/// How long until [trayTooltip] for [snaps] changes on its own (a value
/// kept through a passing failure turns old); null when nothing will.
Duration? nextTooltipChange(
  Map<ProviderId, ProviderSnapshot> snaps,
  DateTime now,
) {
  Duration? next;
  for (final s in snaps.values) {
    final until = s.graceUntil;
    if (until == null || !inGrace(s, now)) continue;
    final d = until.difference(now);
    if (next == null || d < next) next = d;
  }
  return next;
}

/// Tray tooltip: app name, then one line per visible provider, the most
/// used first. Within [trayTooltipMax] a line is kept whole, shortened to
/// its first window, or left out ("외 N개" says how many).
String trayTooltip(
  Map<ProviderId, ProviderSnapshot> snaps,
  List<ProviderId> visible, {
  DateTime? now,
}) {
  final at = now ?? DateTime.now().toUtc();
  final shown = [for (final id in visible) ?snaps[id]];
  final order = [for (var i = 0; i < shown.length; i++) i]
    ..sort((a, b) {
      final d = _urgency(shown[b]).compareTo(_urgency(shown[a]));
      return d != 0 ? d : a.compareTo(b);
    });
  final lines = ['토큰모리'];
  var length = lines.first.length;
  bool fits(String line, {int reserve = 0}) =>
      length + 1 + line.length + reserve <= trayTooltipMax;
  for (var k = 0; k < order.length; k++) {
    final s = shown[order[k]];
    final left = order.length - k - 1;
    // Room for "외 N개" when more lines may follow.
    final reserve = left > 0 ? 6 : 0;
    String? line;
    for (final candidate in [providerLine(s, now: at), _shortLine(s, at)]) {
      if (fits(candidate, reserve: reserve)) {
        line = candidate;
        break;
      }
    }
    if (line == null) {
      final more = '외 ${order.length - k}개';
      if (fits(more)) lines.add(more);
      break;
    }
    lines.add(line);
    length += 1 + line.length;
  }
  return lines.join('\n');
}
