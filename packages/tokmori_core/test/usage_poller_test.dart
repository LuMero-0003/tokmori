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

  test('refreshOne collects one provider and joins one in flight', () async {
    final gate = Completer<void>();
    final a = FakeCollector(ProviderId.claude, (_) async {
      await gate.future;
      return okSnap(ProviderId.claude, 1);
    });
    final b = FakeCollector(
      ProviderId.codex,
      (_) async => okSnap(ProviderId.codex, 2),
    );
    final poller = UsagePoller(collectors: [a, b]);
    // A global refresh is running; a retry of one provider shares it.
    final all = poller.refreshNow();
    final one = poller.refreshOne(ProviderId.claude);
    gate.complete();
    await Future.wait([all, one]);
    expect(a.calls, 1);
    expect(b.calls, 1);
    // On its own it collects only that provider.
    await poller.refreshOne(ProviderId.claude);
    expect(a.calls, 2);
    expect(b.calls, 1);
    // A disabled provider is not collected.
    poller.setEnabled(ProviderId.codex, false);
    await poller.refreshOne(ProviderId.codex);
    expect(b.calls, 1);
  });

  test(
    'a manual refreshOne goes through while the provider backs off',
    () async {
      final bad = FakeCollector(
        ProviderId.codex,
        (_) async => throw StateError('boom'),
      );
      final poller = UsagePoller(
        collectors: [bad],
        interval: const Duration(hours: 1),
      );
      poller.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bad.calls, 1);
      await poller.refreshOne(ProviderId.codex);
      expect(bad.calls, 2);
      poller.stop();
    },
  );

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

  test('review #2: a hanging collector does not delay another provider '
      'due at a different time', () async {
    final hang = Completer<ProviderSnapshot>();
    var aCalls = 0;
    final a = FakeCollector(ProviderId.antigravity, (_) {
      aCalls++;
      // First fetch is quick, every later one hangs.
      return aCalls == 1
          ? Future.value(okSnap(ProviderId.antigravity, 1))
          : hang.future;
    });
    final b = FakeCollector(ProviderId.claude, (_) async {
      // Finishes later than `a`, so the two are due at different times.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return okSnap(ProviderId.claude, 2);
    });
    final poller = UsagePoller(
      collectors: [a, b],
      interval: const Duration(milliseconds: 60),
      collectTimeout: const Duration(seconds: 30),
    );
    poller.start();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    poller.stop();
    expect(a.calls, 2, reason: 'second fetch of a is still hanging');
    // b: t=0, ~80, ~160, ~240, ~320 -> at least 3 even on a slow machine.
    expect(b.calls, greaterThanOrEqualTo(3));
    hang.complete(okSnap(ProviderId.antigravity, 1));
  });

  test(
    'refreshNow after the fast provider finished starts only that one',
    () async {
      final slow = Completer<ProviderSnapshot>();
      final fast = FakeCollector(
        ProviderId.claude,
        (_) async => okSnap(ProviderId.claude, 1),
      );
      final slowC = FakeCollector(ProviderId.codex, (_) => slow.future);
      final poller = UsagePoller(collectors: [fast, slowC]);
      final f1 = poller.refreshNow();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fast.calls, 1);
      final f2 = poller.refreshNow();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fast.calls, 2);
      expect(slowC.calls, 1);
      slow.complete(okSnap(ProviderId.codex, 2));
      await Future.wait([f1, f2]);
      expect(slowC.calls, 1);
    },
  );

  test('review #14: a fetch started before disable is not adopted after '
      're-enable; a new fetch is started', () async {
    final gates = <Completer<ProviderSnapshot>>[];
    final c = FakeCollector(ProviderId.codex, (_) {
      final g = Completer<ProviderSnapshot>();
      gates.add(g);
      return g.future;
    });
    final poller = UsagePoller(collectors: [c]);
    poller.start();
    await Future<void>.delayed(Duration.zero);
    expect(c.calls, 1);
    poller.setEnabled(ProviderId.codex, false);
    poller.setEnabled(ProviderId.codex, true);
    await Future<void>.delayed(Duration.zero);
    expect(c.calls, 2, reason: 're-enable starts a fresh fetch');

    gates[0].complete(okSnap(ProviderId.codex, 11)); // old generation
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(poller.current, isEmpty, reason: 'old result is dropped');

    gates[1].complete(okSnap(ProviderId.codex, 22));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(poller.current[ProviderId.codex]!.windows.single.usedPercent, 22);
    poller.stop();
  });

  test('review #14: refreshNow after re-enable while the old fetch is '
      'in flight does not share the old fetch', () async {
    final gates = <Completer<ProviderSnapshot>>[];
    final c = FakeCollector(ProviderId.codex, (_) {
      final g = Completer<ProviderSnapshot>();
      gates.add(g);
      return g.future;
    });
    final poller = UsagePoller(collectors: [c]);
    final f1 = poller.refreshNow();
    poller.setEnabled(ProviderId.codex, false);
    poller.setEnabled(ProviderId.codex, true);
    final f2 = poller.refreshNow();
    expect(c.calls, 2);
    gates[1].complete(okSnap(ProviderId.codex, 22));
    await f2;
    gates[0].complete(okSnap(ProviderId.codex, 11));
    await f1;
    expect(poller.current[ProviderId.codex]!.windows.single.usedPercent, 22);
  });

  test('review #15: wall clock moving back does not stop polling', () async {
    var offset = Duration.zero;
    final a = FakeCollector(
      ProviderId.claude,
      (_) async => okSnap(ProviderId.claude, 1),
    );
    final poller = UsagePoller(
      collectors: [a],
      interval: const Duration(milliseconds: 40),
      clock: () => DateTime.now().add(offset),
    );
    poller.start();
    // Between two polls the system clock is set back one hour.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    offset = const Duration(hours: -1);
    final before = a.calls;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    poller.stop();
    expect(a.calls - before, greaterThanOrEqualTo(3));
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
  group('reset (review 0.3.1 I-3: the credential changed)', () {
    test('drops the cached value, the failures and the fetch in flight, '
        'and collects at once', () async {
      final gates = <Completer<ProviderSnapshot>>[];
      final c = FakeCollector(ProviderId.opencodeGo, (_) {
        final g = Completer<ProviderSnapshot>();
        gates.add(g);
        return g.future;
      });
      final poller = UsagePoller(
        collectors: [c],
        initial: {ProviderId.opencodeGo: okSnap(ProviderId.opencodeGo, 50)},
      );
      poller.start();
      await Future<void>.delayed(Duration.zero);
      expect(c.calls, 1);

      poller.reset(ProviderId.opencodeGo);
      expect(
        poller.current,
        isEmpty,
        reason: 'the old key\'s values are not shown under the new key',
      );
      await Future<void>.delayed(Duration.zero);
      expect(c.calls, 2, reason: 'the new key is asked at once');

      gates[0].complete(okSnap(ProviderId.opencodeGo, 11)); // old key
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(poller.current, isEmpty, reason: 'the old answer is dropped');

      gates[1].complete(okSnap(ProviderId.opencodeGo, 22));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(
        poller.current[ProviderId.opencodeGo]!.windows.single.usedPercent,
        22,
      );
      poller.stop();
    });

    test('clears the backoff of the old key (review 2 M-6)', () async {
      // Always failing: only the backoff decides how often it is asked.
      final c = FakeCollector(
        ProviderId.opencodeGo,
        (prev) async => staleFrom(
          ProviderId.opencodeGo,
          prev,
          SnapshotStatus.error,
          'x',
          DateTime.utc(2026),
        ),
      );
      final poller = UsagePoller(
        collectors: [c],
        interval: const Duration(milliseconds: 40),
      );
      for (var i = 0; i < 5; i++) {
        await poller.refreshNow();
      }
      // Five failures: the next try would wait 40 ms * 2^5 (1.3 s).
      poller.start();
      final before = c.calls;
      poller.reset(ProviderId.opencodeGo);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      poller.stop();
      // From one failure again: asked at once, after 80 ms and 160 ms more.
      expect(c.calls - before, greaterThanOrEqualTo(3));
    });

    test('a provider that is off stays off and is not collected', () async {
      final c = FakeCollector(
        ProviderId.opencodeGo,
        (_) async => okSnap(ProviderId.opencodeGo, 1),
      );
      final poller = UsagePoller(collectors: [c])
        ..setEnabled(ProviderId.opencodeGo, false)
        ..start();
      poller.reset(ProviderId.opencodeGo);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.calls, 0);
      expect(poller.current, isEmpty);
      poller.stop();
    });
  });
}
