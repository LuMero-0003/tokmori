import '../models.dart';

abstract class UsageCollector {
  ProviderId get id;

  /// Never throws. `previous` supplies windows to keep when this fetch fails.
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous});
}

/// A failed fetch: keeps the last good plan (and plan change), windows and `fetchedAt` from
/// [previous] (never shows 0%) and sets [status] and [message]. Without a
/// previous snapshot the windows are empty and `fetchedAt` is [now].
ProviderSnapshot staleFrom(
  ProviderId id,
  ProviderSnapshot? previous,
  SnapshotStatus status,
  String message,
  DateTime now,
) {
  return ProviderSnapshot(
    provider: id,
    plan: previous?.plan,
    windows: previous?.windows ?? const [],
    fetchedAt: previous?.fetchedAt ?? now,
    status: status,
    message: message,
    balances: previous?.balances ?? const [],
    balanceAvailable: previous?.balanceAvailable,
  );
}
