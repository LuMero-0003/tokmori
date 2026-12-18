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

/// Name of the CLI the user has to install or run for [id].
String providerTool(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude Code',
  ProviderId.codex => 'Codex CLI',
  ProviderId.antigravity => 'agy CLI',
};

/// "방금 갱신", "3분 전 갱신", "2시간 전 갱신", "1일 전 갱신".
String updatedAgoText(DateTime fetchedAt, DateTime now) {
  final ago = now.difference(fetchedAt);
  if (ago < const Duration(minutes: 1)) return '방금 갱신';
  if (ago < const Duration(hours: 1)) return '${ago.inMinutes}분 전 갱신';
  if (ago < const Duration(days: 1)) return '${ago.inHours}시간 전 갱신';
  return '${ago.inDays}일 전 갱신';
}

/// What a card or mini ring says about a snapshot that has no fresh values
/// (motion spec §3). Only fixed Korean copy: never raw errors, accounts or
/// command output.
@immutable
class StatusCopy {
  const StatusCopy(this.title, this.detail, this.icon);

  /// First line, e.g. "로그인이 필요해요" or "이전 값 · 8분 전 갱신".
  final String title;

  /// How to fix it, or why the value is old; may be empty.
  final String detail;
  final IconData icon;

  @override
  String toString() => detail.isEmpty ? title : '$title · $detail';
}

/// Null for a fresh snapshot with limits.
StatusCopy? statusCopy(ProviderSnapshot s, DateTime now) {
  final cached = s.windows.isNotEmpty;
  if (s.status == SnapshotStatus.ok) {
    return cached
        ? null
        : const StatusCopy(
            '사용량을 못 읽었어요',
            '새로고침해 주세요',
            Icons.error_outline_rounded,
          );
  }
  final reason = switch (s.status) {
    SnapshotStatus.needsLogin => StatusCopy(
      '로그인이 필요해요',
      switch (s.provider) {
        ProviderId.claude => 'Claude Code를 실행해 주세요',
        ProviderId.codex => 'Codex에 로그인해 주세요',
        ProviderId.antigravity => 'agy에 로그인해 주세요',
      },
      Icons.login_rounded,
    ),
    SnapshotStatus.notInstalled => StatusCopy(
      '설치가 필요해요',
      '${providerTool(s.provider)}를 설치해 주세요',
      Icons.download_rounded,
    ),
    SnapshotStatus.error => const StatusCopy(
      '사용량을 못 읽었어요',
      '새로고침해 주세요',
      Icons.error_outline_rounded,
    ),
    _ => StatusCopy(
      '갱신하지 못했어요',
      _runHint(s) ?? '',
      Icons.history_rounded,
    ),
  };
  if (!cached) return reason;
  // Last good values stay on the ring (grey); say how old and why.
  final why = s.status == SnapshotStatus.stale
      ? (_runHint(s) ?? '')
      : reason.toString();
  return StatusCopy(
    '이전 값 · ${updatedAgoText(s.fetchedAt, now)}',
    why,
    s.status == SnapshotStatus.stale ? Icons.history_rounded : reason.icon,
  );
}

/// The collector's "run the CLI once" hint, the one message worth keeping.
String? _runHint(ProviderSnapshot s) {
  final m = s.message;
  if (m == null || !m.contains('실행해')) return null;
  return m;
}

/// One line for a snapshot without fresh values (tray tooltip).
String statusText(ProviderSnapshot s) =>
    statusCopy(s, DateTime.now().toUtc())?.toString() ?? '';
