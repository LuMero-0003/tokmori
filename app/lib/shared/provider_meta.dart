import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'theme.dart';

/// The short name shown everywhere (cards, settings, widget, tray,
/// notifications, Mori, statistics). Antigravity is shown as "Gemini"; its
/// id, stored keys and tool names stay `antigravity` / agy.
String providerName(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude',
  ProviderId.codex => 'Codex',
  ProviderId.antigravity => 'Gemini',
  ProviderId.deepseek => 'DeepSeek',
  ProviderId.opencodeGo => 'OpenCode',
};

/// The service's full name, shown when the short name is hovered. New
/// providers add theirs here.
String providerFullName(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude Code',
  ProviderId.codex => 'ChatGPT Codex',
  ProviderId.antigravity => 'Gemini Antigravity',
  ProviderId.deepseek => 'DeepSeek',
  ProviderId.opencodeGo => 'OpenCode Go',
};

/// One-letter tag used in the desktop widget.
String providerInitial(ProviderId id) => switch (id) {
  ProviderId.claude => 'C',
  ProviderId.codex => 'X',
  ProviderId.antigravity => 'G',
  ProviderId.deepseek => 'DS',
  ProviderId.opencodeGo => 'O',
};

/// The app's own 16x16 pixel drawing of each provider (no vendor logo
/// files are bundled; sources in design/providers/make_icons.py). Codex
/// has light ink for the dark theme. This is the one place to swap them
/// back: [ProviderIcon] falls back to [providerIcon].
String providerIconAsset(ProviderId id, Brightness brightness) => switch (id) {
  ProviderId.claude => 'assets/providers/claude.png',
  ProviderId.codex =>
    brightness == Brightness.dark
        ? 'assets/providers/codex_dark.png'
        : 'assets/providers/codex.png',
  ProviderId.antigravity => 'assets/providers/antigravity.png',
  ProviderId.deepseek => 'assets/providers/deepseek.png',
  ProviderId.opencodeGo => 'assets/providers/opencode.png',
};

/// Target sizes (logical) of the provider icons: card titles, the
/// DeepSeek strip and settings rows; compact cards and the strip's small form.
const providerIconTitle = 21.0;
const providerIconSmall = 16.0;

/// The logical size a 16x16 pixel icon is drawn at for a [target] size so
/// each of its pixels covers a whole number of screen pixels at [dpr]: the
/// whole multiple nearest the target (a tie goes to the smaller one), at
/// least one screen pixel per icon pixel. Never a blurry or uneven 1.5x.
/// For [providerIconTitle]: 16 at 100 %, 25.6 at 125 %, 21.3 (2x) at
/// 150 %, 24 at 200 %.
double pixelIconSize(double target, double dpr) {
  final k = (target * dpr / 16 - 0.5 - 1e-9).ceil();
  return (k < 1 ? 1 : k) * 16 / dpr;
}

/// A provider's pixel icon, drawn at [pixelIconSize] for the target [size]
/// (so it takes that drawn size in the layout) without smoothing; its full
/// name for screen readers.
/// Falls back to the Material [providerIcon] when the picture cannot be
/// loaded.
class ProviderIcon extends StatelessWidget {
  const ProviderIcon(this.provider, {super.key, required this.size});

  final ProviderId provider;

  /// The target size; see [pixelIconSize].
  final double size;

  @override
  Widget build(BuildContext context) {
    final drawn = pixelIconSize(size, MediaQuery.devicePixelRatioOf(context));
    return SizedBox.square(
      dimension: drawn,
      child: Center(
        child: Image.asset(
          providerIconAsset(provider, Theme.of(context).brightness),
          width: drawn,
          height: drawn,
          // Without it a 16 px picture is never scaled up.
          fit: BoxFit.fill,
          filterQuality: FilterQuality.none,
          isAntiAlias: false,
          semanticLabel: providerFullName(provider),
          errorBuilder: (context, error, stack) => Icon(
            providerIcon(provider),
            size: drawn,
            color: TokColors.accent,
            semanticLabel: providerFullName(provider),
          ),
        ),
      ),
    );
  }
}

/// The Material fallback of [ProviderIcon].
IconData providerIcon(ProviderId id) => switch (id) {
  ProviderId.claude => Icons.flare_rounded,
  ProviderId.codex => Icons.code_rounded,
  ProviderId.antigravity => Icons.public_rounded,
  ProviderId.deepseek => Icons.account_balance_wallet_outlined,
  ProviderId.opencodeGo => Icons.speed_rounded,
};

/// Name of the CLI the user has to install or run for [id].
String providerTool(ProviderId id) => switch (id) {
  ProviderId.claude => 'Claude Code',
  ProviderId.codex => 'Codex CLI',
  // Shown as "Gemini", but the tool to install is Antigravity's.
  ProviderId.antigravity => 'Antigravity CLI(agy)',
  ProviderId.deepseek => 'DeepSeek API 키',
  ProviderId.opencodeGo => 'OpenCode 개인 키',
};

/// Providers still marked "실험적" (checked against the docs only).
bool isExperimentalProvider(ProviderId id) =>
    id == ProviderId.deepseek || id == ProviderId.opencodeGo;

/// The small outlined "실험적" label next to a provider's name.
class ExperimentalChip extends StatelessWidget {
  const ExperimentalChip({
    super.key,
    required this.style,
    required this.border,
  });

  final TextStyle style;
  final Color border;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border.all(color: border),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Text('실험적', style: style),
    ),
  );
}

/// The services with usage limits (rings) that are on by default, in
/// display order (OpenCode Go has limits too, but is off by default).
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

/// What went wrong for [reason] (title) and what happens next or what to
/// do (detail). The only place failure wording comes from.
StatusCopy failureCopy(FailureReason reason, ProviderId p) {
  final tool = providerTool(p);
  return switch (reason) {
    FailureReason.rateLimited => const StatusCopy(
      '요청이 잠시 제한됐어요',
      '잠시 후 자동으로 다시 시도해요',
      Icons.hourglass_top_rounded,
    ),
    FailureReason.network => const StatusCopy(
      '인터넷에 연결할 수 없어요',
      '연결되면 자동으로 다시 시도해요',
      Icons.wifi_off_rounded,
    ),
    FailureReason.timeout => const StatusCopy(
      '응답이 너무 늦어요',
      '잠시 후 자동으로 다시 시도해요',
      Icons.timer_outlined,
    ),
    FailureReason.serverError => StatusCopy(
      '${providerName(p)} 서버에 문제가 있어요',
      '잠시 후 자동으로 다시 시도해요',
      Icons.cloud_off_rounded,
    ),
    FailureReason.badResponse => const StatusCopy(
      '응답을 읽지 못했어요',
      '토큰모리 업데이트를 확인해 주세요',
      Icons.error_outline_rounded,
    ),
    FailureReason.auth => StatusCopy('로그인이 만료됐어요', switch (p) {
      ProviderId.claude => 'Claude Code를 한 번 실행해 주세요',
      ProviderId.codex => 'Codex를 한 번 실행해 주세요',
      ProviderId.antigravity => 'agy를 실행해 로그인해 주세요',
      ProviderId.deepseek || ProviderId.opencodeGo => '설정에서 키를 확인해 주세요',
    }, Icons.login_rounded),
    FailureReason.cliMissing => StatusCopy(
      '$tool를 찾지 못했어요',
      '$tool를 설치해 주세요',
      Icons.download_rounded,
    ),
    FailureReason.cliTimeout => StatusCopy(
      '$tool가 응답하지 않아요',
      '$tool를 한 번 실행해 확인해 주세요',
      Icons.timer_outlined,
    ),
    FailureReason.unknown => const StatusCopy(
      '갱신하지 못했어요',
      '새로고침해 주세요',
      Icons.history_rounded,
    ),
  };
}

/// The quiet line a card shows while [s]'s values are kept through a
/// passing failure (see `inGrace`): what happens next. Null otherwise.
String? graceHint(ProviderSnapshot s, DateTime now) {
  final f = s.failure;
  if (f == null || !inGrace(s, now)) return null;
  return failureCopy(f, s.provider).detail;
}

/// Null for a fresh snapshot with limits (or a balance that suffices), and
/// for values kept through a passing failure while they are recent.
StatusCopy? statusCopy(ProviderSnapshot s, DateTime now) {
  final cached = s.hasValues;
  if (inGrace(s, now)) return null;
  // Values from the last run, no success yet in this one: still waiting,
  // or a passing failure (with its reason). A lasting problem (login,
  // missing tool) is told below like for any old values.
  if (s.cached && cached && s.status == SnapshotStatus.stale) {
    final f = s.failure;
    final why = f == null ? null : failureCopy(f, s.provider);
    return StatusCopy(
      '저장된 값 · ${updatedAgoText(s.fetchedAt, now)}',
      why == null
          ? '새 값을 가져오는 중이에요'
          : [why.title, why.detail].where((t) => t.isNotEmpty).join(' · '),
      Icons.history_rounded,
    );
  }
  final failure = s.failure;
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
    SnapshotStatus.needsLogin when s.provider == ProviderId.opencodeGo =>
      _openCodeCopy(s.message),
    SnapshotStatus.needsLogin => StatusCopy('로그인이 필요해요', switch (s.provider) {
      ProviderId.claude => 'Claude Code를 실행해 주세요',
      ProviderId.codex => 'Codex에 로그인해 주세요',
      ProviderId.antigravity => 'Antigravity CLI(agy)에 로그인해 주세요',
      ProviderId.deepseek || ProviderId.opencodeGo => '',
    }, Icons.login_rounded),
    SnapshotStatus.rejected when s.provider == ProviderId.opencodeGo =>
      const StatusCopy(
        openCodeGoRejectedMessage,
        '설정에서 키를 확인해 주세요',
        Icons.key_off_rounded,
      ),
    SnapshotStatus.rejected => const StatusCopy(
      '키가 거절됐어요',
      'API 키를 확인해 주세요',
      Icons.key_off_rounded,
    ),
    SnapshotStatus.stale || SnapshotStatus.error
        when failure != null && failure != FailureReason.unknown =>
      failureCopy(failure, s.provider),
    SnapshotStatus.stale
        when s.provider == ProviderId.deepseek ||
            s.provider == ProviderId.opencodeGo =>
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
    _ => const StatusCopy('갱신하지 못했어요', '', Icons.history_rounded),
  };
  if (!cached) return reason;
  // Last good values stay on the ring (grey); say how old and why.
  final known = failure != null && failure != FailureReason.unknown;
  final why = s.status != SnapshotStatus.stale || known
      ? reason.toString()
      : s.provider == ProviderId.deepseek || s.provider == ProviderId.opencodeGo
      ? reason.detail
      : '';
  return StatusCopy(
    '이전 값 · ${updatedAgoText(s.fetchedAt, now)}',
    why,
    s.status == SnapshotStatus.stale ? Icons.history_rounded : reason.icon,
  );
}

/// OpenCode Go without values: no key, a key this PC cannot open, or no
/// Go subscription. Only the collector's fixed messages are matched.
StatusCopy _openCodeCopy(String? message) => switch (message) {
  openCodeGoReenterMessage => const StatusCopy(
    openCodeGoReenterMessage,
    '저장된 키를 이 PC에서 열 수 없어요',
    Icons.key_rounded,
  ),
  openCodeGoNotSubscribedMessage => const StatusCopy(
    openCodeGoNotSubscribedMessage,
    'OpenCode 콘솔에서 Go를 구독하면 연결돼요',
    Icons.lock_outline_rounded,
  ),
  _ => const StatusCopy(
    openCodeGoNoKeyMessage,
    '설정에서 개인 키를 입력해 주세요',
    Icons.key_rounded,
  ),
};

const _lowBalance = StatusCopy(
  '잔액이 부족해요',
  '충전하면 다시 쓸 수 있어요',
  Icons.savings_outlined,
);

/// One line for a snapshot without fresh values (tray tooltip).
String statusText(ProviderSnapshot s) =>
    statusCopy(s, DateTime.now().toUtc())?.toString() ?? '';
