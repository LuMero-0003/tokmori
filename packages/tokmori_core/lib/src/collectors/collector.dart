import '../models.dart';

abstract class UsageCollector {
  ProviderId get id;

  /// Never throws. `previous` supplies windows to keep when this fetch fails.
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous});
}

/// A failed fetch: keeps the last good plan (and plan change), windows and `fetchedAt` from
/// [previous] (never shows 0%) and sets [status], [message] and [failure]
/// ([retryAfter] only with a rate limit). Without a previous snapshot the
/// windows are empty and `fetchedAt` is [now].
ProviderSnapshot staleFrom(
  ProviderId id,
  ProviderSnapshot? previous,
  SnapshotStatus status,
  String message,
  DateTime now, {
  FailureReason failure = FailureReason.unknown,
  Duration? retryAfter,
  int? httpStatus,
}) {
  return ProviderSnapshot(
    provider: id,
    plan: previous?.plan,
    windows: previous?.windows ?? const [],
    fetchedAt: previous?.fetchedAt ?? now,
    status: status,
    message: message,
    balances: previous?.balances ?? const [],
    balanceAvailable: previous?.balanceAvailable,
    failure: failure,
    retryAfter: failure == FailureReason.rateLimited ? retryAfter : null,
    httpStatus: httpStatus,
    // Restored values stay marked as such until a success replaces them.
    cached: previous?.cached ?? false,
  );
}
