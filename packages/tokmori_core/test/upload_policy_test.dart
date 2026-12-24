import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  final at = DateTime.utc(2026, 12, 24, 9);
  late Duration now;
  late UploadPolicy policy;
  const settle = UploadPolicy.settle;

  setUp(() {
    now = const Duration(hours: 1);
    policy = UploadPolicy(monotonic: () => now);
  });

  ProviderSnapshot snap(
    ProviderId id, {
    double pct = 10,
    SnapshotStatus status = SnapshotStatus.ok,
    bool cached = false,
    Duration fetched = Duration.zero,
    Duration reset = const Duration(hours: 2),
    List<UsageWindow>? windows,
  }) => ProviderSnapshot(
    provider: id,
    windows:
        windows ??
        [
          UsageWindow(
            id: '5h',
            label: '5시간',
            usedPercent: pct,
            resetAt: at.add(reset),
          ),
        ],
    fetchedAt: at.add(fetched),
    status: status,
    failure: status == SnapshotStatus.ok ? null : FailureReason.network,
    cached: cached,
  );

  void see(List<ProviderSnapshot> snaps) =>
      policy.onSnapshots({for (final s in snaps) s.provider: s});

  /// One upload that works, started when it is due.
  void upload() {
    now += policy.dueIn!;
    policy.started();
    policy.succeeded();
  }

  test('nothing is due before the first answer', () {
    expect(policy.dueIn, isNull);
    see([snap(ProviderId.claude, cached: true, status: SnapshotStatus.stale)]);
    expect(policy.dueIn, isNull);
    now += const Duration(hours: 2);
    expect(policy.dueIn, isNull);
  });

  test('a changed value is due once the other services had time to answer', () {
    see([snap(ProviderId.claude)]);
    expect(policy.dueIn, settle);
    now += const Duration(seconds: 4);
    see([snap(ProviderId.claude), snap(ProviderId.codex)]);
    expect(
      policy.dueIn,
      settle - const Duration(seconds: 4),
      reason: 'counted from the first change, so it cannot be put off',
    );
    now += settle;
    expect(policy.dueIn, Duration.zero);
  });

  test('the same content again only gets the heartbeat', () {
    see([snap(ProviderId.claude)]);
    upload();
    now += const Duration(minutes: 5);
    see([
      snap(
        ProviderId.claude,
        fetched: const Duration(minutes: 5),
        // Providers report the same reset a little apart each time.
        reset: const Duration(hours: 2, milliseconds: 900),
      ),
    ]);
    expect(policy.dueIn, const Duration(minutes: 10));
    now += const Duration(minutes: 10);
    expect(policy.dueIn, Duration.zero);
    upload();
    expect(policy.dueIn, UploadPolicy.heartbeat);
  });

  test('a moved reset or another window is a change', () {
    see([snap(ProviderId.claude)]);
    upload();
    now += const Duration(minutes: 5);
    see([snap(ProviderId.claude, reset: const Duration(hours: 7))]);
    expect(policy.dueIn, settle);
    upload();
    now += const Duration(minutes: 5);
    see([
      snap(
        ProviderId.claude,
        windows: [UsageWindow(id: '7d', label: '주간', usedPercent: 10)],
      ),
    ]);
    expect(policy.dueIn, settle);
  });

  test('never more often than once a minute', () {
    see([snap(ProviderId.claude)]);
    upload();
    now += const Duration(seconds: 5);
    see([snap(ProviderId.claude, pct: 11)]);
    expect(policy.dueIn, const Duration(seconds: 55));
    // Back to what was uploaded: no reason is left but the heartbeat.
    see([snap(ProviderId.claude)]);
    expect(policy.dueIn, UploadPolicy.heartbeat - const Duration(seconds: 5));
  });

  test('a failed cycle is no reason, the heartbeat goes on', () {
    see([snap(ProviderId.claude)]);
    upload();
    now += const Duration(minutes: 5);
    see([snap(ProviderId.claude, status: SnapshotStatus.stale)]);
    expect(policy.dueIn, const Duration(minutes: 10));
    see([
      snap(
        ProviderId.claude,
        status: SnapshotStatus.needsLogin,
        windows: const [],
      ),
    ]);
    expect(policy.dueIn, const Duration(minutes: 10));
    // The same values answered again afterwards: still nothing new.
    see([snap(ProviderId.claude)]);
    expect(policy.dueIn, const Duration(minutes: 10));
  });

  test('a service turned off drops out, also the last one', () {
    see([snap(ProviderId.claude), snap(ProviderId.codex)]);
    upload();
    now += const Duration(minutes: 5);
    see([snap(ProviderId.claude)]);
    expect(policy.dueIn, settle);
    upload();
    now += const Duration(minutes: 5);
    see([]);
    expect(policy.dueIn, settle);
  });

  test('turning off a service with only saved values counts too', () {
    // The Gist may still show it from the last run.
    see([
      snap(ProviderId.claude, cached: true, status: SnapshotStatus.stale),
      snap(ProviderId.codex, cached: true, status: SnapshotStatus.stale),
    ]);
    see([snap(ProviderId.claude, cached: true, status: SnapshotStatus.stale)]);
    expect(policy.dueIn, settle);
  });

  test('DeepSeek is not in the payload: turning it off changes nothing', () {
    final ds = snap(ProviderId.deepseek, windows: const []);
    see([snap(ProviderId.claude), ds]);
    upload();
    see([snap(ProviderId.claude)]);
    expect(policy.dueIn, UploadPolicy.heartbeat);
  });

  test('nothing is due while an upload runs; a change meanwhile is kept', () {
    see([snap(ProviderId.claude)]);
    now += policy.dueIn!;
    policy.started();
    expect(policy.dueIn, isNull);
    see([snap(ProviderId.claude, pct: 12)]);
    expect(policy.dueIn, isNull);
    now += const Duration(seconds: 2);
    policy.succeeded();
    expect(policy.dueIn, const Duration(seconds: 58));
  });

  test('failures back off up to 30 minutes, whatever changes', () {
    see([snap(ProviderId.claude)]);
    now += policy.dueIn!;
    for (final minutes in [2, 4, 8, 16, 30, 30]) {
      policy
        ..started()
        ..failed();
      see([snap(ProviderId.claude, pct: minutes + 0.5)]);
      expect(policy.dueIn, Duration(minutes: minutes));
      now += policy.dueIn!;
    }
    policy
      ..started()
      ..succeeded();
    expect(policy.dueIn, UploadPolicy.heartbeat);
    now += const Duration(minutes: 1);
    see([snap(ProviderId.claude, pct: 77)]);
    expect(policy.dueIn, settle, reason: 'the backoff is forgotten');
  });

  test('a failed heartbeat is tried again', () {
    see([snap(ProviderId.claude)]);
    upload();
    now += policy.dueIn!;
    policy
      ..started()
      ..failed();
    expect(policy.dueIn, const Duration(minutes: 2));
  });

  test('retrySoon ends the backoff, not the minute between uploads', () {
    see([snap(ProviderId.claude)]);
    now += policy.dueIn!;
    policy
      ..started()
      ..failed();
    now += const Duration(seconds: 10);
    policy.retrySoon();
    expect(policy.dueIn, const Duration(seconds: 50));
  });
}
