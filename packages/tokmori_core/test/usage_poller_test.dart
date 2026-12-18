import 'dart:async';

import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

class FakeCollector implements UsageCollector {
  @override
  final ProviderId id;
  final Future<ProviderSnapshot> Function(ProviderSnapshot? previous) body;
  int calls = 0;
  FakeCollector(this.id, this.body);

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) {
    calls++;
    return body(previous);
  }
}

ProviderSnapshot okSnap(ProviderId id, double pct) => ProviderSnapshot(
  provider: id,
  windows: [UsageWindow(id: '5h', label: '5시간', usedPercent: pct)],
  fetchedAt: DateTime.utc(2026, 12, 18, 12),
  status: SnapshotStatus.ok,
);

void main() {
  test('a throwing collector does not stop the others', () async {
    final good = FakeCollector(
      ProviderId.claude,
      (_) async => okSnap(ProviderId.claude, 42),
    );
    final bad = FakeCollector(
      ProviderId.codex,
      (_) async => throw StateError('boom'),
    );
    final previous = okSnap(ProviderId.codex, 10);
    final poller = UsagePoller(
      collectors: [good, bad],
      initial: {ProviderId.codex: previous},
    );
    final emitted = <Map<ProviderId, ProviderSnapshot>>[];
    final sub = poller.stream.listen(emitted.add);

    await poller.refreshNow();
    await Future<void>.delayed(Duration.zero);

    expect(poller.current[ProviderId.claude]!.status, SnapshotStatus.ok);
    final codex = poller.current[ProviderId.codex]!;
    expect(codex.status, SnapshotStatus.error);
    expect(codex.windows, previous.windows);
    expect(codex.fetchedAt, previous.fetchedAt);
    expect(emitted, isNotEmpty);
    expect(
      emitted.any((m) => m[ProviderId.claude]?.status == SnapshotStatus.ok),
      isTrue,
    );
    await sub.cancel();
    poller.stop();
  });

  test('emits after each provider finishes', () async {
    final slow = Completer<ProviderSnapshot>();
    final fast = FakeCollector(
      ProviderId.claude,
      (_) async => okSnap(ProviderId.claude, 1),
    );
    final slowC = FakeCollector(ProviderId.codex, (_) => slow.future);
    final poller = UsagePoller(collectors: [fast, slowC]);
    final emitted = <Map<ProviderId, ProviderSnapshot>>[];
    final sub = poller.stream.listen(emitted.add);

    final f = poller.refreshNow();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(emitted.length, 1);
    expect(emitted.single.keys, [ProviderId.claude]);

    slow.complete(okSnap(ProviderId.codex, 2));
    await f;
    await Future<void>.delayed(Duration.zero);
    expect(emitted.length, 2);
    expect(emitted.last.keys.toSet(), {ProviderId.claude, ProviderId.codex});
    await sub.cancel();
  });

  test('collectors receive the previous snapshot', () async {
    ProviderSnapshot? seen;
    final c = FakeCollector(ProviderId.claude, (prev) async {
      seen = prev;
      return okSnap(ProviderId.claude, 5);
    });
    final initial = okSnap(ProviderId.claude, 1);
    final poller = UsagePoller(
      collectors: [c],
      initial: {ProviderId.claude: initial},
    );
    await poller.refreshNow();
    expect(seen, initial);
    await poller.refreshNow();
    expect(seen!.windows.single.usedPercent, 5);
  });

  test('overlapping refreshNow calls invoke each collector once', () async {
    final gate = Completer<void>();
    final a = FakeCollector(ProviderId.claude, (_) async {
      await gate.future;
      return okSnap(ProviderId.claude, 1);
    });
    final b = FakeCollector(ProviderId.codex, (_) async {
      await gate.future;
      return okSnap(ProviderId.codex, 2);
    });
    final poller = UsagePoller(collectors: [a, b]);
    final f1 = poller.refreshNow();
    final f2 = poller.refreshNow();
    gate.complete();
    await Future.wait([f1, f2]);
    expect(a.calls, 1);
    expect(b.calls, 1);

    await poller.refreshNow();
    expect(a.calls, 2);
  });

  test('setEnabled(false) removes the provider from current', () async {
    final a = FakeCollector(
      ProviderId.claude,
      (_) async => okSnap(ProviderId.claude, 1),
    );
    final b = FakeCollector(
      ProviderId.codex,
      (_) async => okSnap(ProviderId.codex, 2),
    );
    final poller = UsagePoller(collectors: [a, b]);
    await poller.refreshNow();
    expect(poller.current.keys.toSet(), {ProviderId.claude, ProviderId.codex});

    final emitted = <Map<ProviderId, ProviderSnapshot>>[];
    final sub = poller.stream.listen(emitted.add);
    poller.setEnabled(ProviderId.codex, false);
    await Future<void>.delayed(Duration.zero);
    expect(poller.current.keys, [ProviderId.claude]);
    expect(emitted.last.keys, [ProviderId.claude]);

    await poller.refreshNow();
    expect(b.calls, 1);
    expect(poller.current.keys, [ProviderId.claude]);

    poller.setEnabled(ProviderId.codex, true);
    await poller.refreshNow();
    expect(b.calls, 2);
    expect(poller.current.keys.toSet(), {ProviderId.claude, ProviderId.codex});
    await sub.cancel();
  });

  test('a result arriving after disable is dropped', () async {
    final gate = Completer<ProviderSnapshot>();
    final a = FakeCollector(ProviderId.codex, (_) => gate.future);
    final poller = UsagePoller(collectors: [a]);
    final f = poller.refreshNow();
    poller.setEnabled(ProviderId.codex, false);
    gate.complete(okSnap(ProviderId.codex, 9));
    await f;
    expect(poller.current, isEmpty);
  });

  test('a collector that never finishes times out to stale', () async {
    final hang = FakeCollector(
      ProviderId.antigravity,
      (_) => Completer<ProviderSnapshot>().future,
    );
    final poller = UsagePoller(
      collectors: [hang],
      collectTimeout: const Duration(milliseconds: 50),
    );
    await poller.refreshNow();
    expect(
      poller.current[ProviderId.antigravity]!.status,
      SnapshotStatus.stale,
    );
  });

  test('start polls on the interval', () async {
    final a = FakeCollector(
      ProviderId.claude,
      (_) async => okSnap(ProviderId.claude, 1),
    );
    final poller = UsagePoller(
      collectors: [a],
      interval: const Duration(milliseconds: 40),
    );
    poller.start();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    poller.stop();
    final callsAtStop = a.calls;
    expect(callsAtStop, greaterThanOrEqualTo(2));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(a.calls, callsAtStop);
  });

  test('failing provider backs off while healthy one keeps polling', () async {
    final good = FakeCollector(
      ProviderId.claude,
      (_) async => okSnap(ProviderId.claude, 1),
    );
    final bad = FakeCollector(
      ProviderId.codex,
      (_) async => throw StateError('boom'),
    );
    final poller = UsagePoller(
      collectors: [good, bad],
      interval: const Duration(milliseconds: 40),
    );
    poller.start();
    await Future<void>.delayed(const Duration(milliseconds: 330));
    poller.stop();
    // good: ~every 40 ms. bad: t=0, +80, +160 (then +320) -> about 3.
    expect(good.calls, greaterThanOrEqualTo(5));
    expect(bad.calls, lessThan(good.calls));
    expect(bad.calls, inInclusiveRange(2, 4));
  });

  test('backoffDelay doubles and caps at 30 minutes', () {
    const i = Duration(minutes: 5);
    expect(backoffDelay(i, 0), i);
    expect(backoffDelay(i, 1), const Duration(minutes: 10));
    expect(backoffDelay(i, 2), const Duration(minutes: 20));
    expect(backoffDelay(i, 3), const Duration(minutes: 30));
    expect(backoffDelay(i, 40), const Duration(minutes: 30));
    expect(
      backoffDelay(const Duration(minutes: 15), 1),
      const Duration(minutes: 30),
    );
  });
}
