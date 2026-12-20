import 'package:tokmori_core/tokmori_core.dart';

final fixedNow = DateTime.utc(2026, 12, 18, 12);

UsageWindow win(
  String id,
  String label,
  double pct, {
  Duration? duration,
  Duration? resetIn,
}) => UsageWindow(
  id: id,
  label: label,
  duration: duration,
  usedPercent: pct,
  resetAt: resetIn == null ? null : fixedNow.add(resetIn),
);

ProviderSnapshot claudeSnap({
  double fiveHour = 42,
  double week = 55,
  double fable = 5,
  SnapshotStatus status = SnapshotStatus.ok,
  String? message,
}) => ProviderSnapshot(
  provider: ProviderId.claude,
  plan: 'pro',
  windows: [
    win(
      '5h',
      '5시간',
      fiveHour,
      duration: const Duration(hours: 5),
      resetIn: const Duration(hours: 2, minutes: 10),
    ),
    win(
      '7d',
      '주간',
      week,
      duration: const Duration(days: 7),
      resetIn: const Duration(days: 3, hours: 8),
    ),
    win('7d:fable', '주간 · Fable', fable, duration: const Duration(days: 7)),
  ],
  fetchedAt: fixedNow.subtract(const Duration(minutes: 3)),
  status: status,
  message: message,
);

ProviderSnapshot codexSnap({double fiveHour = 87, double week = 31}) =>
    ProviderSnapshot(
      provider: ProviderId.codex,
      plan: 'plus',
      windows: [
        win(
          '5h',
          '5시간',
          fiveHour,
          duration: const Duration(hours: 5),
          resetIn: const Duration(minutes: 35),
        ),
        win(
          '7d',
          '주간',
          week,
          duration: const Duration(days: 7),
          resetIn: const Duration(days: 5, hours: 2),
        ),
      ],
      fetchedAt: fixedNow.subtract(const Duration(minutes: 3)),
      status: SnapshotStatus.ok,
    );

ProviderSnapshot agySnap({double week = 20}) => ProviderSnapshot(
  provider: ProviderId.antigravity,
  windows: [
    win(
      'weekly',
      '주간',
      week,
      duration: const Duration(days: 7),
      resetIn: const Duration(days: 4, hours: 6),
    ),
  ],
  fetchedAt: fixedNow.subtract(const Duration(minutes: 3)),
  status: SnapshotStatus.ok,
);

Map<ProviderId, ProviderSnapshot> allSnaps() => {
  ProviderId.claude: claudeSnap(),
  ProviderId.codex: codexSnap(),
  ProviderId.antigravity: agySnap(),
};

/// A collector that returns a fixed snapshot and never touches the network.
class FakeCollector implements UsageCollector {
  @override
  final ProviderId id;
  final ProviderSnapshot snapshot;
  int calls = 0;
  FakeCollector(this.snapshot) : id = snapshot.provider;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    calls++;
    return snapshot;
  }
}

/// DeepSeek's balance (the documented example).
ProviderSnapshot dsSnap({bool available = true}) => ProviderSnapshot(
  provider: ProviderId.deepseek,
  windows: const [],
  fetchedAt: fixedNow.subtract(const Duration(minutes: 3)),
  status: SnapshotStatus.ok,
  balances: const [
    Balance(
      currency: BalanceCurrency.cny,
      total: '110.00',
      granted: '10.00',
      toppedUp: '100.00',
    ),
  ],
  balanceAvailable: available,
);

/// OpenCode Go with all three documented windows.
ProviderSnapshot ocSnap({
  double rolling = 42,
  double weekly = 18,
  double monthly = 7,
  SnapshotStatus status = SnapshotStatus.ok,
  String? message,
}) => ProviderSnapshot(
  provider: ProviderId.opencodeGo,
  windows: [
    win(
      '5h',
      '5시간',
      rolling,
      duration: const Duration(hours: 5),
      resetIn: const Duration(hours: 3),
    ),
    win(
      '7d',
      '주간',
      weekly,
      duration: const Duration(days: 7),
      resetIn: const Duration(days: 2, hours: 12),
    ),
    win(
      '30d',
      '월간',
      monthly,
      duration: const Duration(days: 30),
      resetIn: const Duration(days: 22),
    ),
  ],
  fetchedAt: fixedNow.subtract(const Duration(minutes: 3)),
  status: status,
  message: message,
);

/// Claude reporting only per-model weekly limits (review A3).
ProviderSnapshot scopedOnlySnap() => ProviderSnapshot(
  provider: ProviderId.claude,
  plan: 'max_5x',
  windows: [
    win('7d:opus', '주간 · Opus', 12, duration: const Duration(days: 7)),
    win(
      '7d:fable',
      '주간 · Fable',
      40,
      duration: const Duration(days: 7),
      resetIn: const Duration(days: 2),
    ),
  ],
  fetchedAt: fixedNow.subtract(const Duration(minutes: 3)),
  status: SnapshotStatus.ok,
);
