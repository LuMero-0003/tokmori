import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../shared/provider_meta.dart';
import 'phone_state.dart';

/// Values the PC uploaded longer ago than this are dimmed.
const phoneOldAfter = Duration(minutes: 30);

/// Not to be taken for current: from too long ago, or (the phone's clock
/// was changed) from a time still to come.
bool phoneIsOld(DateTime uploadedAt, DateTime now) {
  final ago = now.difference(uploadedAt);
  return ago > phoneOldAfter || ago < -syncClockTolerance;
}

/// "3분 전 갱신": when the PC uploaded, not when the phone asked.
String phoneUpdatedText(DateTime uploadedAt, DateTime now) =>
    now.difference(uploadedAt) < -syncClockTolerance
    ? '갱신 시각을 알 수 없어요'
    : updatedAgoText(uploadedAt, now);

/// A limit whose reset time has passed: only the PC knows the new value.
const phoneResetPassed = 'PC 갱신 대기';

/// [entry] as the snapshot a card shows.
ProviderSnapshot phoneSnapshot(
  ProviderId id,
  SyncEntry entry, {
  required DateTime uploadedAt,
}) => ProviderSnapshot(
  provider: id,
  plan: entry.plan,
  windows: entry.windows,
  fetchedAt: entry.fetchedAt ?? uploadedAt,
  status: switch (entry.status) {
    SyncStatus.ok => SnapshotStatus.ok,
    SyncStatus.stale => SnapshotStatus.stale,
    SyncStatus.needsLogin => SnapshotStatus.needsLogin,
    SyncStatus.none => SnapshotStatus.notInstalled,
  },
);

/// `statusCopy` for the phone: whatever is wrong is wrong on the PC, and
/// is put right there.
StatusCopy? phoneStatusCopy(ProviderSnapshot s, DateTime now) {
  if (s.status == SnapshotStatus.ok && s.hasValues) return null;
  final reason = switch (s.status) {
    SnapshotStatus.needsLogin => const StatusCopy(
      'PC 로그인이 필요해요',
      'PC의 토큰모리에서 확인해 주세요',
      Icons.login_rounded,
    ),
    SnapshotStatus.stale => const StatusCopy(
      'PC가 새 값을 받지 못했어요',
      'PC가 받으면 여기에도 보여요',
      Icons.history_rounded,
    ),
    _ => const StatusCopy(
      'PC에 값이 없어요',
      'PC에 이 서비스가 설치되어 있는지 확인해 주세요',
      Icons.download_rounded,
    ),
  };
  if (!s.hasValues) return reason;
  return StatusCopy(
    '이전 값 · ${updatedAgoText(s.fetchedAt, now)}',
    reason.title,
    reason.icon,
  );
}

StatusCopy phoneProblemCopy(PhoneProblem p) => switch (p) {
  PhoneProblem.offline => const StatusCopy(
    '인터넷에 연결할 수 없어요',
    '연결되면 다시 가져와요',
    Icons.wifi_off_rounded,
  ),
  PhoneProblem.gone => const StatusCopy(
    '연결이 끊어졌어요',
    'PC에서 연결을 해제한 것 같아요. PC의 설정 → 모바일 연결에서 새 코드를 받아 다시 연결해 주세요.',
    Icons.link_off_rounded,
  ),
  PhoneProblem.rateLimited => const StatusCopy(
    'GitHub 요청이 잠시 제한됐어요',
    '잠시 후 자동으로 다시 가져와요',
    Icons.hourglass_top_rounded,
  ),
  PhoneProblem.newer => const StatusCopy(
    '앱을 업데이트하세요',
    'PC의 토큰모리가 이 앱보다 새 버전이라 새 값을 읽을 수 없어요',
    Icons.system_update_rounded,
  ),
  PhoneProblem.unreadable => const StatusCopy(
    'PC가 올린 내용을 읽지 못했어요',
    '잠시 후 다시 시도해 주세요',
    Icons.error_outline_rounded,
  ),
  PhoneProblem.unsaved => const StatusCopy(
    '이 폰에 저장하지 못했어요',
    '저장 공간을 확인하고 다시 시도해 주세요',
    Icons.save_outlined,
  ),
};

/// Why a code could not be linked.
String phoneLinkError(PhoneProblem p) => switch (p) {
  PhoneProblem.gone => '이 코드의 연결을 찾지 못했어요. PC에 보이는 코드를 다시 확인해 주세요.',
  PhoneProblem.unreadable => '토큰모리가 만든 코드가 아니에요. PC에 보이는 코드를 다시 확인해 주세요.',
  PhoneProblem.offline => '인터넷에 연결할 수 없어요. 연결을 확인하고 다시 시도해 주세요.',
  PhoneProblem.rateLimited => 'GitHub 요청이 잠시 제한됐어요. 조금 뒤 다시 시도해 주세요.',
  PhoneProblem.newer => phoneProblemCopy(p).title,
  PhoneProblem.unsaved => '이 폰에 저장하지 못했어요. 저장 공간을 확인하고 다시 시도해 주세요.',
};
