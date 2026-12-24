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

  void see(List<ProviderSnapshot> snaps, {Set<ProviderId>? enabled}) =>
      policy.onSnapshots({
        for (final s in snaps) s.provider: s,
      }, enabled: enabled ?? {for (final s in snaps) s.provider});

  /// What an upload started now sends.
  SyncPayload start() => policy.start(at);

  /// One upload that works, started when it is due.
  SyncPayload upload() {
    now += policy.dueIn!;
    final p = start();
    policy.succeeded();
    return p;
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

  group('after a restart', () {
    ProviderSnapshot saved(ProviderId id) =>
        snap(id, cached: true, status: SnapshotStatus.stale);

    UploadPolicy restored(
      List<ProviderSnapshot> uploaded, {
      Duration uploadedAgo = const Duration(minutes: 5),
      Duration triedAgo = const Duration(minutes: 5),
      int failures = 0,
    }) => UploadPolicy(
      monotonic: () => now,
      last: UploadRecord(
        payload: SyncPayload.of(uploaded, uploadedAt: at.subtract(uploadedAgo)),
        triedAt: at.subtract(triedAgo),
        failures: failures,
      ),
      now: at,
    );

    test('the same values are not uploaded again, the heartbeat goes on', () {
      policy = restored([snap(ProviderId.claude)]);
      see([saved(ProviderId.claude)]);
      expect(policy.dueIn, isNull, reason: 'no answer of this run yet');
      see([snap(ProviderId.claude)]);
      expect(policy.dueIn, const Duration(minutes: 10));
      see([snap(ProviderId.claude, pct: 11)]);
      expect(policy.dueIn, settle);
    });

    test('the minute between uploads and the backoff go on', () {
      policy = restored([
        snap(ProviderId.claude),
      ], triedAgo: const Duration(seconds: 20));
      see([snap(ProviderId.claude, pct: 11)]);
      expect(policy.dueIn, const Duration(seconds: 40));
      policy = restored([snap(ProviderId.claude)], failures: 3);
      see([snap(ProviderId.claude, pct: 11)]);
      expect(policy.dueIn, const Duration(minutes: 3));
    });

    test('a service turned off since is removed, no saved value goes up', () {
      policy = restored([snap(ProviderId.claude), snap(ProviderId.codex)]);
      see([saved(ProviderId.claude)]);
      expect(policy.dueIn, settle);
      final p = upload();
      expect(p.providers.keys, [ProviderId.claude]);
      expect(p.providers.values.single.windows, isEmpty);
    });

    test('one that has not answered yet is not one turned off', () {
      policy = restored([snap(ProviderId.claude), snap(ProviderId.codex)]);
      see(
        [snap(ProviderId.claude)],
        enabled: {ProviderId.claude, ProviderId.codex},
      );
      expect(policy.dueIn, const Duration(minutes: 10));
    });

    test('all turned off: the empty payload goes up', () {
      policy = restored([snap(ProviderId.claude)]);
      see([]);
      expect(policy.dueIn, settle);
      expect(upload().providers, isEmpty);
      expect(policy.dueIn, UploadPolicy.heartbeat);
    });

    test('a clock set back does not stop the uploads', () {
      policy = restored(
        [snap(ProviderId.claude)],
        uploadedAgo: const Duration(days: -3),
        triedAgo: const Duration(days: -3),
      );
      see([snap(ProviderId.claude)]);
      expect(policy.dueIn, UploadPolicy.heartbeat);
    });

    test('the record is what a restart needs, and survives the disk', () {
      see([snap(ProviderId.claude)]);
      upload();
      see([snap(ProviderId.claude, pct: 30)]);
      now += policy.dueIn!;
      policy.start(at.add(const Duration(minutes: 1)));
      policy.failed();
      final r = UploadRecord.fromJson(policy.record.toJson(), now: at)!;
      expect(r.failures, 1);
      expect(r.triedAt, at.add(const Duration(minutes: 1)));
      expect(r.payload!.uploadedAt, at);
      expect(
        r.payload!.providers[ProviderId.claude]!.windows.single.usedPercent,
        10,
      );
      for (final bad in [
        null,
        3,
        {'failures': -1},
        {'failures': 'x'},
        {'failures': 0, 'triedAt': 5},
        {'failures': 0, 'payload': '{{{'},
      ]) {
        expect(UploadRecord.fromJson(bad, now: at), isNull, reason: '$bad');
      }
    });
  });

  test('what was sent is what counts as uploaded (a failure meanwhile)', () {
    see([snap(ProviderId.claude)]);
    upload();
    now += const Duration(minutes: 5);
    see([snap(ProviderId.claude, pct: 20)]);
    // The next answer fails before the change went up.
    see([snap(ProviderId.claude, pct: 20, status: SnapshotStatus.stale)]);
    final sent = upload().providers[ProviderId.claude]!;
    expect(sent.status, SyncStatus.stale);
    expect(sent.windows.single.usedPercent, 20);
    // Back with the same percentage: the phone still says "old".
    now += const Duration(minutes: 5);
    see([snap(ProviderId.claude, pct: 20)]);
    expect(policy.dueIn, settle);
    expect(upload().providers[ProviderId.claude]!.status, SyncStatus.ok);
  });

  test('what never goes up is no change', () {
    List<UsageWindow> windows(double last, String scope) => [
      for (var i = 1; i <= 16; i++)
        UsageWindow(id: '${i}h', label: '', usedPercent: 1),
      UsageWindow(id: '7d:$scope', label: '', usedPercent: last),
    ];
    see([snap(ProviderId.claude, windows: windows(1, 'a'))]);
    upload();
    see([
      snap(ProviderId.claude, windows: windows(2, 'b')).copyWith(plan: 'odd'),
    ]);
    expect(policy.dueIn, UploadPolicy.heartbeat);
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
    start();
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
      start();
      policy.failed();
      see([snap(ProviderId.claude, pct: minutes + 0.5)]);
      expect(policy.dueIn, Duration(minutes: minutes));
      now += policy.dueIn!;
    }
    start();
    policy.succeeded();
    expect(policy.dueIn, UploadPolicy.heartbeat);
    now += const Duration(minutes: 1);
    see([snap(ProviderId.claude, pct: 77)]);
    expect(policy.dueIn, settle, reason: 'the backoff is forgotten');
  });

  test('a failed heartbeat is tried again', () {
    see([snap(ProviderId.claude)]);
    upload();
    now += policy.dueIn!;
    start();
    policy.failed();
    expect(policy.dueIn, const Duration(minutes: 2));
  });

  test('retrySoon ends the backoff, not the minute between uploads', () {
    see([snap(ProviderId.claude)]);
    now += policy.dueIn!;
    start();
    policy.failed();
    now += const Duration(seconds: 10);
    policy.retrySoon();
    expect(policy.dueIn, const Duration(seconds: 50));
  });
}
