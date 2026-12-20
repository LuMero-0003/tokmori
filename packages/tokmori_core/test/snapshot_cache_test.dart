import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/temp_tree.dart';

void main() {
  final at = DateTime.utc(2026, 12, 20, 9, 30);
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('tokmori_cache_');
    path = p.join(dir.path, 'last_usage.json');
  });
  tearDown(() => deleteTempTree(dir));

  ProviderSnapshot good(ProviderId id, {double pct = 42}) => ProviderSnapshot(
    provider: id,
    plan: 'max_5x',
    windows: [
      UsageWindow(
        id: '5h',
        label: '5시간',
        duration: const Duration(hours: 5),
        usedPercent: pct,
        resetAt: at.add(const Duration(hours: 2)),
      ),
      UsageWindow(id: '7d:fable', label: '주간 · Fable', usedPercent: 5),
    ],
    fetchedAt: at,
    status: SnapshotStatus.ok,
    message: 'secret-ish text',
  );

  test('round trip keeps plan, windows and fetchedAt; marked cached', () async {
    await writeSnapshotCache(path, [good(ProviderId.claude)]);
    final back = readSnapshotCache(path);
    final s = back[ProviderId.claude]!;
    expect(s.cached, isTrue);
    expect(s.status, SnapshotStatus.stale);
    expect(s.plan, 'max_5x');
    expect(s.windows, good(ProviderId.claude).windows);
    expect(s.fetchedAt, at);
    expect(s.message, isNull);
    expect(s.failure, isNull);
  });

  test('only plan, windows and fetchedAt are written; no balances', () async {
    final ds = ProviderSnapshot(
      provider: ProviderId.deepseek,
      windows: const [],
      fetchedAt: at,
      status: SnapshotStatus.ok,
      balances: const [
        Balance(
          currency: BalanceCurrency.cny,
          total: '110.00',
          granted: '10.00',
          toppedUp: '100.00',
        ),
      ],
    );
    await writeSnapshotCache(path, [good(ProviderId.codex), ds]);
    final text = File(path).readAsStringSync();
    expect(text, isNot(contains('secret-ish')));
    expect(text, isNot(contains('110')));
    expect(text, isNot(contains('deepseek')));
    final json = jsonDecode(text) as Map<String, dynamic>;
    final entry =
        (json['providers'] as Map<String, dynamic>)['codex']
            as Map<String, dynamic>;
    expect(entry.keys.toSet(), {'plan', 'fetchedAt', 'windows'});
    expect(readSnapshotCache(path).keys, [ProviderId.codex]);
  });

  test('a snapshot that is not ok is never written', () async {
    await writeSnapshotCache(path, [
      good(ProviderId.claude).copyWith(status: SnapshotStatus.stale),
    ]);
    expect(readSnapshotCache(path), isEmpty);
  });

  test('missing, damaged or foreign files read as empty', () async {
    expect(readSnapshotCache(path), isEmpty);
    for (final text in [
      '',
      '{{{',
      '[]',
      '{"version":99,"providers":{}}',
      '{"version":1,"providers":[]}',
    ]) {
      File(path).writeAsStringSync(text);
      expect(readSnapshotCache(path), isEmpty, reason: text);
    }
  });

  test('a bad entry is skipped, the others kept', () async {
    await writeSnapshotCache(path, [good(ProviderId.claude)]);
    final json = jsonDecode(File(path).readAsStringSync()) as Map;
    (json['providers'] as Map)['codex'] = {'windows': 'nope'};
    (json['providers'] as Map)['nobody'] = {'windows': []};
    File(path).writeAsStringSync(jsonEncode(json));
    expect(readSnapshotCache(path).keys, [ProviderId.claude]);
  });

  test('a file over the size bound is ignored', () async {
    File(path).writeAsStringSync('x' * (snapshotCacheMaxBytes + 1));
    expect(readSnapshotCache(path), isEmpty);
  });

  test('windows per provider are bounded', () async {
    final many = ProviderSnapshot(
      provider: ProviderId.claude,
      windows: [
        for (var i = 0; i < 40; i++)
          UsageWindow(id: '7d:m$i', label: '주간 · M$i', usedPercent: 1),
      ],
      fetchedAt: at,
      status: SnapshotStatus.ok,
    );
    await writeSnapshotCache(path, [many]);
    expect(readSnapshotCache(path)[ProviderId.claude]!.windows.length, 16);
  });

  test('the write is atomic: no temp file is left', () async {
    await writeSnapshotCache(path, [good(ProviderId.claude)]);
    expect(File('$path.tmp').existsSync(), isFalse);
    expect(readSnapshotCache(path), hasLength(1));
  });
}
