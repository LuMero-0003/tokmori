import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

/// The short name shown everywhere (cards, settings, widget, tray,
/// notifications, Mori, statistics). Antigravity is shown as "Gemini"; its
/// id, stored keys and tool names stay `antigravity` / agy.
String providerName(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude',
  ProviderId.codex => 'Codex',
  ProviderId.antigravity => 'Gemini',
  ProviderId.deepseek => 'DeepSeek',
};

/// The service's full name, shown when the short name is hovered. New
/// providers add theirs here.
String providerFullName(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude Code',
  ProviderId.codex => 'ChatGPT Codex',
  ProviderId.antigravity => 'Gemini Antigravity',
  ProviderId.deepseek => 'DeepSeek',
};

/// One-letter tag used in the desktop widget.
String providerInitial(ProviderId id) => switch (id) {
  ProviderId.claude => 'C',
  ProviderId.codex => 'X',
  ProviderId.antigravity => 'G',
  ProviderId.deepseek => 'DS',
};

IconData providerIcon(ProviderId id) => switch (id) {
  ProviderId.claude => Icons.flare_rounded,
  ProviderId.codex => Icons.code_rounded,
  ProviderId.antigravity => Icons.public_rounded,
  // A neutral icon: no DeepSeek logo or brand art.
  ProviderId.deepseek => Icons.account_balance_wallet_outlined,
};

/// Name of the CLI the user has to install or run for [id].
String providerTool(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude Code',
  ProviderId.codex => 'Codex CLI',
  // Shown as "Gemini", but the tool to install is Antigravity's.
  ProviderId.antigravity => 'Antigravity CLI(agy)',
  ProviderId.deepseek => 'DeepSeek API 키',
};

/// The services with usage limits (rings), in display order.
const limitProviderIds = [
  ProviderId.claude,
  ProviderId.codex,
  ProviderId.antigravity,
];

/// Providers that report a prepaid balance instead of usage limits: no
/// ring, no percent, no alerts, no statistics.
bool isBalanceProvider(ProviderId id) => id == ProviderId.deepseek;

/// Providers that report usage limits, in display order.
List<ProviderId> limitProviders(Iterable<ProviderId> ids) => [
  for (final id in ids)
    if (!isBalanceProvider(id)) id,
];

// balanceAmount, compactBalance and balanceParts live in core
// (balanceDisplayTexts), so the DeepSeek collector checks what is shown.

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

/// Null for a fresh snapshot with limits (or a balance that suffices).
StatusCopy? statusCopy(ProviderSnapshot s, DateTime now) {
  final cached = s.hasValues;
  if (s.status == SnapshotStatus.ok) {
    if (s.balanceAvailable == false) return _lowBalance;
    return cached
        ? null
        : const StatusCopy(
            '사용량을 못 읽었어요',
            '새로고침해 주세요',
            Icons.error_outline_rounded,
          );
  }
  final reason = switch (s.status) {
    SnapshotStatus.needsLogin
        when s.provider == ProviderId.deepseek &&
            s.message == deepSeekDeclinedMessage =>
      const StatusCopy(
        deepSeekDeclinedMessage,
        deepSeekDeclinedHelp,
        Icons.key_rounded,
      ),
    SnapshotStatus.needsLogin when s.provider == ProviderId.deepseek =>
      const StatusCopy('키를 찾지 못했어요', deepSeekKeyPlaces, Icons.key_rounded),
    SnapshotStatus.needsLogin => StatusCopy('로그인이 필요해요', switch (s.provider) {
      ProviderId.claude => 'Claude Code를 실행해 주세요',
      ProviderId.codex => 'Codex에 로그인해 주세요',
      ProviderId.antigravity => 'Antigravity CLI(agy)에 로그인해 주세요',
      ProviderId.deepseek => '',
    }, Icons.login_rounded),
    SnapshotStatus.rejected => const StatusCopy(
      '키가 거절됐어요',
      'API 키를 확인해 주세요',
      Icons.key_off_rounded,
    ),
    SnapshotStatus.stale when s.provider == ProviderId.deepseek =>
      const StatusCopy('갱신하지 못했어요', '잠시 후 다시 시도해요', Icons.history_rounded),
    SnapshotStatus.notInstalled => StatusCopy(
      // "Gemini · 설치가 필요해요" would send the user to the wrong app.
      s.provider == ProviderId.antigravity
          ? 'Antigravity 설치가 필요해요'
          : '설치가 필요해요',
      '${providerTool(s.provider)}를 설치해 주세요',
      Icons.download_rounded,
    ),
    SnapshotStatus.error => const StatusCopy(
      '사용량을 못 읽었어요',
      '새로고침해 주세요',
      Icons.error_outline_rounded,
    ),
    _ => StatusCopy('갱신하지 못했어요', _runHint(s) ?? '', Icons.history_rounded),
  };
  if (!cached) return reason;
  // Last good values stay on the ring (grey); say how old and why.
  final why = s.status == SnapshotStatus.stale
      ? (s.provider == ProviderId.deepseek ? reason.detail : _runHint(s) ?? '')
      : reason.toString();
  return StatusCopy(
    '이전 값 · ${updatedAgoText(s.fetchedAt, now)}',
    why,
    s.status == SnapshotStatus.stale ? Icons.history_rounded : reason.icon,
  );
}

const _lowBalance = StatusCopy(
  '잔액이 부족해요',
  '충전하면 다시 쓸 수 있어요',
  Icons.savings_outlined,
);

/// The collector's "run the CLI once" hint, the one message worth keeping.
String? _runHint(ProviderSnapshot s) {
  final m = s.message;
  if (m == null || !m.contains('실행해')) return null;
  return m;
}

/// One line for a snapshot without fresh values (tray tooltip).
String statusText(ProviderSnapshot s) =>
    statusCopy(s, DateTime.now().toUtc())?.toString() ?? '';
