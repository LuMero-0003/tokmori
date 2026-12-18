import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

String providerName(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude',
  ProviderId.codex => 'Codex',
  ProviderId.antigravity => 'Antigravity',
};

/// One-letter tag used in the desktop widget.
String providerInitial(ProviderId id) => switch (id) {
  ProviderId.claude => 'C',
  ProviderId.codex => 'X',
  ProviderId.antigravity => 'A',
};

IconData providerIcon(ProviderId id) => switch (id) {
  ProviderId.claude => Icons.flare_rounded,
  ProviderId.codex => Icons.code_rounded,
  ProviderId.antigravity => Icons.public_rounded,
};

/// "pro" -> "Pro", "claude_max" -> "Claude Max". Null or blank -> null.
String? planLabel(String? plan) {
  if (plan == null || plan.trim().isEmpty) return null;
  return plan
      .trim()
      .split(RegExp(r'[_\s]+'))
      .where((p) => p.isNotEmpty)
      .map((p) => p[0].toUpperCase() + p.substring(1))
      .join(' ');
}

/// Korean fallback when a snapshot has no message of its own.
String statusText(ProviderSnapshot s) {
  final m = s.message;
  if (m != null && m.isNotEmpty) return m;
  return switch (s.status) {
    SnapshotStatus.ok => '',
    SnapshotStatus.stale => '오래된 값이에요',
    SnapshotStatus.needsLogin => '로그인이 필요해요',
    SnapshotStatus.notInstalled => '설치되어 있지 않아요',
    SnapshotStatus.error => '사용량을 가져오지 못했어요',
  };
}
