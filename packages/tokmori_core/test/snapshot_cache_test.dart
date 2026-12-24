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

  test('a file written by 0.3.6 is read', () {
    // Hashed scopes, a plan as the provider spelled it.
    File(path).writeAsStringSync(
      '{"version":1,"providers":{"claude":{"plan":"Max_5x",'
      '"fetchedAt":"2026-12-20T09:30:00.123456Z","windows":['
      '{"id":"5h","label":"5시간","durationSeconds":18000,"usedPercent":42.0,'
      '"resetAt":"2026-12-20T11:30:00.000Z"},'
      '{"id":"7d:x1a2b3c4d","label":"주간 · 기타 한도","usedPercent":5.0},'
      '{"id":"7d:opus-123","label":"주간 · Opus 123","usedPercent":6.0}]}}}',
    );
    final s = readSnapshotCache(path)[ProviderId.claude]!;
    expect(s.plan, 'max_5x');
    expect(s.fetchedAt, DateTime.utc(2026, 12, 20, 9, 30, 0, 123, 456));
    expect(s.windows.map((w) => (w.id, w.label, w.usedPercent)), [
      ('5h', '5시간', 42.0),
      ('7d:x1', '주간 · 기타 한도', 5.0),
      ('7d:x2', '주간 · 기타 한도', 6.0),
    ]);
    expect(s.windows.first.resetAt, at.add(const Duration(hours: 2)));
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

  group('review 0.3.5 #2: only safe text reaches the file', () {
    const email = 'kim.minsu@example.com';
    ProviderSnapshot risky() => ProviderSnapshot(
      provider: ProviderId.claude,
      plan: email,
      windows: [
        UsageWindow(id: '5h', label: '5시간', usedPercent: 10),
        UsageWindow(id: '7d:$email', label: '주간 · $email', usedPercent: 5),
        UsageWindow(
          id: '7d:gemini-pro',
          label: '주간 · Gemini Pro',
          usedPercent: 7,
        ),
        UsageWindow(
          id: '7d:${'x' * 80}',
          label: '주간 · ${'y' * 80}',
          usedPercent: 3,
        ),
        UsageWindow(id: 'org_0123456789abcdef', label: 'org', usedPercent: 1),
      ],
      fetchedAt: at,
      status: SnapshotStatus.ok,
    );

    test('ids, labels and plans from the provider are not written', () {
      final text = encodeSnapshotCache([risky()]);
      expect(text, isNot(contains('example.com')));
      expect(text, isNot(contains('kim.minsu')));
      expect(text, isNot(contains('0123456789abcdef')));
      expect(text, isNot(contains('x' * 20)));
      expect(text, isNot(contains('y' * 20)));
    });

    test('what is written is read back whole', () {
      final back = decodeSnapshotCache(encodeSnapshotCache([risky()]));
      final s = back[ProviderId.claude]!;
      expect(s.windows, hasLength(5));
      expect(s.windows.map((w) => w.id).take(1), ['5h']);
      expect(s.windows[2].label, '주간 · Gemini Pro');
      expect(s.windows[1].label, '주간 · 기타 한도');
      expect(s.plan, isNull, reason: 'not a known plan');
    });

    test('known plans are kept', () {
      final back = decodeSnapshotCache(
        encodeSnapshotCache([risky().copyWith(plan: 'max_5x')]),
      );
      expect(back[ProviderId.claude]!.plan, 'max_5x');
    });

    test('the file stays within the size the reader accepts', () {
      final many = [
        for (final id in ProviderId.values)
          if (id != ProviderId.deepseek)
            risky().copyWith(
              provider: id,
              windows: [
                for (var i = 0; i < 40; i++)
                  UsageWindow(
                    id: '7d:$i${'z' * 60}',
                    label: 'z' * 500,
                    usedPercent: 1,
                  ),
              ],
            ),
      ];
      final text = encodeSnapshotCache(many);
      expect(
        utf8.encode(text).length,
        lessThanOrEqualTo(snapshotCacheMaxBytes),
      );
      expect(decodeSnapshotCache(text), hasLength(many.length));
    });
  });
}
