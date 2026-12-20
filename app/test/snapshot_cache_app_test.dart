// The last good values survive a restart (review A2).
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/stats_state.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'first_run_test.dart' show GatedCollector, saved021;
import 'support/fixtures.dart';
import 'support/temp_tree.dart';

void main() {
  late Directory dir;
  late String file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('tokmori_lastusage_');
    file = p.join(dir.path, 'last_usage.json');
  });
  tearDown(() => deleteTempTree(dir));

  Future<ProviderContainer> start(
    List<UsageCollector> collectors, {
    String settings = saved021,
  }) async {
    SharedPreferences.setMockInitialValues({settingsKey: settings});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        collectorsProvider.overrideWithValue(collectors),
        snapshotCacheFileProvider.overrideWithValue(file),
      ],
    );
    addTearDown(c.dispose);
    // Runs before dispose (last added, first run): every queued write is
    // on disk before the folder goes.
    addTearDown(() async {
      c.read(pollerProvider).stop();
      await c.read(snapshotCacheWriterProvider)?.close();
    });
    return c;
  }

  test('the saved values show before the first answer, as cached', () async {
    await writeSnapshotCache(file, [claudeSnap()]);
    final never = Completer<void>().future;
    final c = await start([
      GatedCollector(claudeSnap(fiveHour: 50), never),
      GatedCollector(codexSnap(), never),
    ]);
    c.listen(snapshotsProvider, (_, _) {});
    final first = await c.read(snapshotsProvider.future);
    final s = first[ProviderId.claude]!;
    expect(s.cached, isTrue);
    expect(s.status, SnapshotStatus.stale);
    expect(s.fetchedAt, claudeSnap().fetchedAt);
    expect(s.windows, claudeSnap().windows);
    // Codex had nothing saved: still loading.
    expect(first.containsKey(ProviderId.codex), isFalse);
    final copy = statusCopy(s, fixedNow)!;
    expect(copy.title, '저장된 값 · 3분 전 갱신');
    expect(copy.detail, '새 값을 가져오는 중이에요');
  });

  test(
    'review 0.3.5 #1: a failed first answer keeps the saved values '
    'marked as saved, with the reason, and ends the first-run check',
    () async {
      await writeSnapshotCache(file, [claudeSnap(), codexSnap()]);
      final c = await start([
        _Failing(ProviderId.claude, FailureReason.rateLimited),
        _Failing(ProviderId.codex, FailureReason.network),
      ]);
      c.read(firstRunProvider);
      final poller = c.read(pollerProvider);
      await poller.refreshNow();
      final s = poller.current[ProviderId.claude]!;
      expect(s.cached, isTrue);
      expect(s.graceUntil, isNull);
      final copy = statusCopy(s, fixedNow)!;
      expect(copy.title, '저장된 값 · 3분 전 갱신');
      expect(copy.detail, contains('요청이 잠시 제한됐어요'));
      for (var i = 0; i < 100 && c.read(firstRunProvider); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(c.read(firstRunProvider), isFalse, reason: 'both were asked');
    },
  );

  test('review 0.3.5 #1: a saved value with a lasting problem says the '
      'problem', () {
    final s = staleFrom(
      ProviderId.claude,
      claudeSnap().copyWith(status: SnapshotStatus.stale, cached: true),
      SnapshotStatus.needsLogin,
      'x',
      fixedNow,
      failure: FailureReason.auth,
    );
    expect(s.cached, isTrue);
    expect(statusCopy(s, fixedNow)!.title, isNot(startsWith('저장된 값')));
  });

  test('each success is saved; a failure keeps the last good one', () async {
    final good = claudeSnap();
    var answer = good;
    final c = await start([
      _Answering(ProviderId.claude, () => answer),
      GatedCollector(codexSnap()),
    ]);
    final poller = c.read(pollerProvider);
    final writer = c.read(snapshotCacheWriterProvider)!;
    await poller.refreshNow();
    await pumpEventQueue();
    await writer.flushed;
    expect(
      readSnapshotCache(file)[ProviderId.claude]?.fetchedAt,
      good.fetchedAt,
    );
    expect(
      readSnapshotCache(file)[ProviderId.codex]?.fetchedAt,
      codexSnap().fetchedAt,
    );

    answer = staleFrom(
      ProviderId.claude,
      good,
      SnapshotStatus.stale,
      'x',
      fixedNow,
      failure: FailureReason.rateLimited,
    );
    // A wrong write would be queued by now; wait for the queue itself.
    final before = File(file).lastModifiedSync();
    await poller.refreshOne(ProviderId.claude);
    expect(poller.current[ProviderId.claude]!.failure, isNotNull);
    await pumpEventQueue();
    await writer.flushed;
    expect(
      readSnapshotCache(file)[ProviderId.claude]?.fetchedAt,
      good.fetchedAt,
    );
    expect(File(file).lastModifiedSync(), before, reason: 'nothing written');
  });

  test('a service turned off loses its saved values', () async {
    await writeSnapshotCache(file, [claudeSnap(), codexSnap()]);
    final c = await start([
      GatedCollector(claudeSnap()),
      GatedCollector(codexSnap()),
    ]);
    c.read(pollerProvider);
    await c
        .read(settingsProvider.notifier)
        .update((s) => s.copyWith(enabled: {ProviderId.claude}));
    await c.read(snapshotCacheWriterProvider)!.flushed;
    expect(readSnapshotCache(file).keys, [ProviderId.claude]);
  });

  test('a saved service that is off is not shown at start', () async {
    await writeSnapshotCache(file, [claudeSnap(), agySnap()]);
    final never = Completer<void>().future;
    final c = await start([
      GatedCollector(claudeSnap(), never),
      GatedCollector(codexSnap(), never),
      GatedCollector(agySnap(), never),
    ]);
    c.listen(snapshotsProvider, (_, _) {});
    final first = await c.read(snapshotsProvider.future);
    expect(first.keys, [ProviderId.claude]);
  });

  test('cached start values fire no alert and are not recorded', () async {
    final cached = claudeSnap(fiveHour: 99)
        .copyWith(status: SnapshotStatus.stale, cached: true);
    final events = AlertEvaluator().evaluate({
      ProviderId.claude: cached,
    }, fixedNow);
    expect(events, isEmpty);
    // The recorder, on and given the saved values, writes nothing.
    final history = p.join(dir.path, 'stats');
    final recorder = UsageRecorder(history)..setEnabled(true, const []);
    await recorder.record([cached]);
    expect(UsageHistory(history).readAll(), isEmpty);
    // A fresh answer is recorded (the recorder works at all).
    await recorder.record([claudeSnap(fiveHour: 99)]);
    expect(UsageHistory(history).readAll(), isNotEmpty);
  });

  test('review 0.3.5 #7: closing waits for a queued drop and takes no '
      'more answers', () async {
    await writeSnapshotCache(file, [claudeSnap(), codexSnap()]);
    final c = await start([
      GatedCollector(claudeSnap()),
      GatedCollector(codexSnap()),
    ]);
    c.read(pollerProvider);
    final w = c.read(snapshotCacheWriterProvider)!;
    // Turned off, then the app quits at once.
    await c
        .read(settingsProvider.notifier)
        .update((s) => s.copyWith(enabled: {ProviderId.claude}));
    await w.close();
    expect(readSnapshotCache(file).keys, [ProviderId.claude]);
    w.onSnapshots({ProviderId.codex: codexSnap()});
    await w.flushed;
    expect(readSnapshotCache(file).keys, [ProviderId.claude]);
  });

  test('the writer drops a service on request (OpenCode key change)', () async {
    final w = SnapshotCacheWriter(file, const {});
    w.onSnapshots({
      ProviderId.claude: claudeSnap(),
      ProviderId.opencodeGo: ocSnap(),
    });
    await w.flushed;
    expect(readSnapshotCache(file).keys.toSet(), {
      ProviderId.claude,
      ProviderId.opencodeGo,
    });
    w.drop(ProviderId.opencodeGo);
    await w.flushed;
    expect(readSnapshotCache(file).keys, [ProviderId.claude]);
  });
}

/// Fails with [reason], keeping what it had (like the real collectors).
class _Failing implements UsageCollector {
  _Failing(this.id, this.reason);
  @override
  final ProviderId id;
  final FailureReason reason;
  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async =>
      staleFrom(
        id,
        previous,
        SnapshotStatus.stale,
        'x',
        fixedNow,
        failure: reason,
      );
}

class _Answering implements UsageCollector {
  _Answering(this.id, this.answer);
  @override
  final ProviderId id;
  final ProviderSnapshot Function() answer;
  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async =>
      answer();
}
