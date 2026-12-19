import 'package:tokmori_core/tokmori_core.dart';

import 'provider_meta.dart';
import 'usage_ring.dart';

/// One tray tooltip line: "Claude 5시간 42% · 주간 55%", shortest window
/// first.
String providerLine(ProviderSnapshot s) {
  if (s.balances.isNotEmpty) {
    final parts = [
      for (final b in s.balances) balanceAmount(b.currency, b.total),
    ].join(' · ');
    final low = s.balanceAvailable == false ? ' · 잔액 부족' : '';
    final stale = s.status == SnapshotStatus.ok ? '' : ' (오래된 값)';
    return '${providerName(s.provider)} $parts$low$stale';
  }
  final sel = selectRings(s.windows);
  // Every window without a scope (OpenCode: 5시간, 주간, 월간); scoped ones
  // (Claude's per-model 주간) stay in the window.
  final parts = [
    for (final w in [sel.outer, sel.inner, ...sel.extras])
      if (w != null && !w.id.contains(':'))
        '${w.label} ${percentText(w.usedPercent)}',
  ];
  final name = providerName(s.provider);
  if (parts.isEmpty) return '$name: ${statusText(s)}';
  final stale = s.status == SnapshotStatus.ok ? '' : ' (오래된 값)';
  return '$name ${parts.join(' · ')}$stale';
}

/// Tray tooltip: app name, then one line per visible provider.
String trayTooltip(
  Map<ProviderId, ProviderSnapshot> snaps,
  List<ProviderId> visible,
) {
  final lines = [
    '토큰모리',
    for (final id in visible)
      if (snaps[id] != null) providerLine(snaps[id]!),
  ];
  // Windows truncates tray tooltips at 127 characters.
  final text = lines.join('\n');
  return text.length <= 127 ? text : text.substring(0, 127);
}
