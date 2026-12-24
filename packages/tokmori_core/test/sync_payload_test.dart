import 'dart:convert';

import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  final at = DateTime.utc(2026, 12, 24, 9, 30);
  final up = DateTime.utc(2026, 12, 24, 9, 31);

  ProviderSnapshot snap(
    ProviderId id, {
    SnapshotStatus status = SnapshotStatus.ok,
    String? plan = 'max_5x',
    List<UsageWindow>? windows,
    bool cached = false,
  }) => ProviderSnapshot(
    provider: id,
    plan: plan,
    windows:
        windows ??
        [
          UsageWindow(
            id: '5h',
            label: '5시간',
            duration: const Duration(hours: 5),
            usedPercent: 42,
            resetAt: at.add(const Duration(hours: 2)),
          ),
          UsageWindow(id: '7d:fable', label: '주간 · Fable', usedPercent: 5),
        ],
    fetchedAt: at,
    status: status,
    message: 'secret-ish text',
    failure: status == SnapshotStatus.ok ? null : FailureReason.serverError,
    httpStatus: status == SnapshotStatus.ok ? null : 599,
    cached: cached,
  );

  SyncPayloadResult decode(String text, {DateTime? now}) =>
      decodeSyncPayload(text, now: now ?? up);

  String encode(Iterable<ProviderSnapshot> snaps, {DateTime? uploadedAt}) =>
      SyncPayload.of(snaps, uploadedAt: uploadedAt ?? up).encode();

  SyncPayload read(String text) => switch (decode(text)) {
    SyncPayloadRead(:final payload) => payload,
    final other => fail('not read: $other'),
  };

  Map<String, dynamic> json(String text) =>
      jsonDecode(text) as Map<String, dynamic>;

  test('round trip', () {
    final p = read(
      encode([
        snap(ProviderId.claude),
        snap(ProviderId.codex, plan: 'plus', status: SnapshotStatus.stale),
      ]),
    );
    expect(p.uploadedAt, up);
    expect(p.providers.keys, [ProviderId.claude, ProviderId.codex]);
    final c = p.providers[ProviderId.claude]!;
    expect(c.status, SyncStatus.ok);
    expect(c.plan, 'max_5x');
    expect(c.fetchedAt, at);
    expect(c.windows, snap(ProviderId.claude).windows);
    expect(p.providers[ProviderId.codex]!.status, SyncStatus.stale);
  });

  test('only the agreed fields are written', () {
    final text = encode([
      for (final s in SnapshotStatus.values) snap(ProviderId.claude, status: s),
      snap(ProviderId.antigravity, status: SnapshotStatus.error),
    ]);
    expect(text, isNot(contains('secret-ish')));
    expect(text, isNot(contains('serverError')));
    expect(text, isNot(contains('599')));
    final j = json(text);
    expect(j.keys.toSet(), {'version', 'uploadedAt', 'providers'});
    for (final e in (j['providers'] as Map<String, dynamic>).values) {
      expect((e as Map).keys.toSet(), {
        'status',
        'plan',
        'fetchedAt',
        'windows',
      });
    }
  });

  test('DeepSeek is left out altogether', () {
    final text = encode([
      ProviderSnapshot(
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
      ),
    ]);
    expect(json(text)['providers'], isEmpty);
    expect(text, isNot(contains('110')));
  });

  test('text from a provider never reaches the payload', () {
    const email = 'kim.minsu@example.com';
    final text = encode([
      snap(
        ProviderId.claude,
        plan: email,
        windows: [
          UsageWindow(id: '7d:$email', label: '주간 · $email', usedPercent: 5),
          UsageWindow(id: 'org_0123456789abcdef', label: 'x', usedPercent: 1),
        ],
      ),
    ]);
    expect(text, isNot(contains('example.com')));
    expect(text, isNot(contains('kim.minsu')));
    expect(text, isNot(contains('0123456789abcdef')));
    final c = read(text).providers[ProviderId.claude]!;
    expect(c.plan, isNull);
    expect(c.windows.map((w) => w.label), ['주간 · 기타 한도', '기타 한도']);
  });

  test('no digit or word of an unknown scope survives', () {
    final text = encode([
      snap(
        ProviderId.claude,
        plan: '  MAX_5X ${' ' * 40}',
        windows: [
          for (final scope in [
            '123-456-789',
            'opus-4711',
            'claude-12-34-56',
            'kim-team',
            'opus-4.5',
            'gpt-5.1-codex-max',
            'gemini-models',
          ])
            UsageWindow(id: '7d:$scope', label: scope, usedPercent: 5),
          UsageWindow(id: '5h:kim-team', label: 'x', usedPercent: 5),
          UsageWindow(id: '99999h', label: 'x', usedPercent: 5),
        ],
      ),
    ]);
    for (final leak in ['123', '456', '789', '4711', '12-34', 'kim', '9999']) {
      expect(text, isNot(contains(leak)));
    }
    final c = read(text).providers[ProviderId.claude]!;
    expect(c.plan, 'max_5x');
    expect(c.windows.map((w) => w.id), [
      '7d:x1',
      '7d:x2',
      '7d:x3',
      '7d:x4',
      '7d:opus-4.5',
      '7d:gpt-5.1-codex-max',
      '7d:gemini-models',
      '5h:x4',
      'x5',
    ]);
  });

  test('two windows that become the same one are written once', () {
    final c = read(
      encode([
        snap(
          ProviderId.antigravity,
          windows: [
            UsageWindow(id: 'weekly', label: '주간', usedPercent: 5),
            UsageWindow(id: '7d', label: '주간', usedPercent: 6),
          ],
        ),
      ]),
    ).providers[ProviderId.antigravity]!;
    expect(c.windows.map((w) => (w.id, w.usedPercent)), [('7d', 5.0)]);
  });

  test('what is written is read, whatever times and lengths come', () {
    final c = read(
      encode([
        ProviderSnapshot(
          provider: ProviderId.claude,
          windows: [
            UsageWindow(
              id: '5h',
              label: '',
              duration: const Duration(days: 9999),
              usedPercent: 5,
              resetAt: DateTime.utc(9999),
            ),
            UsageWindow(
              id: '7d',
              label: '',
              duration: const Duration(seconds: -5),
              usedPercent: 5,
            ),
          ],
          fetchedAt: up.add(const Duration(days: 2)),
          status: SnapshotStatus.ok,
        ),
      ]),
    ).providers[ProviderId.claude]!;
    expect(c.windows.map((w) => (w.duration, w.resetAt)), [
      (null, null),
      (null, null),
    ]);
    expect(c.fetchedAt, up);
  });

  test('status is one of a closed set', () {
    SyncStatus of(SnapshotStatus s, {bool values = true}) => read(
      encode([
        snap(ProviderId.claude, status: s, windows: values ? null : const []),
      ]),
    ).providers[ProviderId.claude]!.status;

    expect(of(SnapshotStatus.ok), SyncStatus.ok);
    expect(of(SnapshotStatus.stale), SyncStatus.stale);
    expect(of(SnapshotStatus.error), SyncStatus.stale);
    expect(of(SnapshotStatus.needsLogin), SyncStatus.needsLogin);
    expect(of(SnapshotStatus.rejected), SyncStatus.needsLogin);
    expect(of(SnapshotStatus.notInstalled), SyncStatus.none);
    expect(of(SnapshotStatus.stale, values: false), SyncStatus.stale);
    expect(of(SnapshotStatus.ok, values: false), SyncStatus.none);
  });

  test('values restored from disk are not included, the status is', () {
    final text = encode([
      snap(ProviderId.claude, status: SnapshotStatus.stale, cached: true),
    ]);
    expect(text, isNot(contains('42')));
    final c = read(text).providers[ProviderId.claude]!;
    expect(c.status, SyncStatus.stale);
    expect(c.windows, isEmpty);
    expect(c.fetchedAt, isNull);
    expect(c.plan, isNull);
  });

  test('within 64 KiB whatever the providers send', () {
    final text = encode([
      for (final id in ProviderId.values)
        snap(
          id,
          windows: [
            for (var i = 0; i < 400; i++)
              UsageWindow(
                id: '7d:$i${'z' * 99}',
                label: 'z' * 500,
                usedPercent: 1,
              ),
          ],
        ),
    ]);
    expect(utf8.encode(text).length, lessThanOrEqualTo(syncPayloadMaxBytes));
    expect(read(text).providers, hasLength(4));
  });

  group('reading', () {
    test('a newer version is told apart, whatever else it holds', () {
      expect(
        decode('{"version":2,"somethingElse":[1]}'),
        isA<SyncPayloadNewer>(),
      );
    });

    test('damage is unreadable, never an exception', () {
      final good = encode([snap(ProviderId.claude)]);
      for (final text in [
        '',
        '{{{',
        '[]',
        'null',
        good.substring(0, good.length ~/ 2),
        '{"providers":{}}',
        '{"version":"1","providers":{}}',
        '{"version":0,"uploadedAt":"2026-12-24T00:00:00Z","providers":{}}',
        '{"version":1,"providers":{}}',
        '{"version":1,"uploadedAt":"soon","providers":{}}',
        '{"version":1,"uploadedAt":"2026-12-24T00:00:00Z","providers":[]}',
        '$good${' ' * syncPayloadMaxBytes}',
      ]) {
        expect(
          decode(text),
          isA<SyncPayloadUnreadable>(),
          reason: text.length > 80 ? text.substring(0, 80) : text,
        );
      }
    });

    test('oversize counts bytes, also for a newer version', () {
      final text = '{"version":2,"x":"${'가' * 30000}"}';
      expect(text.length, lessThan(syncPayloadMaxBytes));
      expect(decode(text), isA<SyncPayloadUnreadable>());
    });

    Map<String, dynamic> good() => json(encode([snap(ProviderId.claude)]));
    Map<String, dynamic> claude(Map<String, dynamic> j) =>
        (j['providers'] as Map)['claude'] as Map<String, dynamic>;
    Map<String, dynamic> window(Map<String, dynamic> j) =>
        (claude(j)['windows'] as List).first as Map<String, dynamic>;

    test('only the payload itself is kept, in its own form', () {
      final j = good();
      j['later'] = 'hello';
      window(j)['label'] = '\u202eevil';
      final p = read(jsonEncode(j));
      expect(p.encode(), encode([snap(ProviderId.claude)]));
      expect(p.encode(), isNot(contains('evil')));
      expect(p.providers.values.single.windows.first.label, '5시간');
    });

    test('a known entry that is damaged damages the payload', () {
      final nested = '${'[' * 20000}${']' * 20000}';
      void bad(void Function(Map<String, dynamic> j) change, [String? why]) {
        final j = good();
        change(j);
        final text = jsonEncode(j).replaceAll('"<nested>"', nested);
        expect(decode(text), isA<SyncPayloadUnreadable>(), reason: why);
      }

      for (final time in [
        '<nested>',
        20261224,
        '20261224',
        '2026-13-45T00:00:00Z',
        '2026-12-24T09:30:00',
        '2026-12-24T09:30:00+09:00',
        '1999-01-01T00:00:00Z',
        '2099-01-01T00:00:00Z',
        '2026-12-24T09:30:00Z${' ' * 100}',
        null,
      ]) {
        bad((j) => j['uploadedAt'] = time, 'uploadedAt $time');
        bad((j) => claude(j)['fetchedAt'] = time, 'fetchedAt $time');
        if (time != null) {
          bad((j) => window(j)['resetAt'] = time, 'reset $time');
        }
      }
      for (final pct in ['<nested>', '42', -1, 100.5, null]) {
        bad((j) => window(j)['usedPercent'] = pct, 'percent $pct');
      }
      for (final d in ['<nested>', -5, 0, 1 << 50, 1.5]) {
        bad((j) => window(j)['durationSeconds'] = d, 'duration $d');
      }
      for (final id in ['<nested>', 5, '', 'x' * 65, null]) {
        bad((j) => window(j)['id'] = id, 'id $id');
      }
      bad((j) => window(j)['id'] = '7d:fable', 'the same id twice');
      bad((j) => claude(j)['windows'] = 'broken');
      bad(
        (j) => claude(j)['windows'] = [
          for (var i = 0; i < 17; i++) {'id': '${i + 1}h', 'usedPercent': 1},
        ],
      );
      bad((j) => claude(j)['status'] = 'exploded');
      bad((j) => claude(j)['plan'] = 5);
      bad((j) => (j['providers'] as Map)['codex'] = 3);
      final inf = jsonEncode(good()).replaceFirst('42.0', '1e999');
      expect(inf, contains('1e999'));
      expect(decode(inf), isA<SyncPayloadUnreadable>());
    });

    test('nothing enabled is not damage, nothing known is', () {
      expect(read(encode(const [])).providers, isEmpty);
      for (final id in ['nobody', 'deepseek']) {
        final j = json(encode(const []));
        j['providers'] = {
          id: {'status': 'ok'},
        };
        expect(decode(jsonEncode(j)), isA<SyncPayloadUnreadable>());
      }
    });

    test('a status without windows comes alone', () {
      Map<String, dynamic> j(Map<String, Object?> entry) =>
          json(encode(const []))..['providers'] = {'claude': entry};
      for (final status in SyncStatus.values) {
        final p = read(jsonEncode(j({'status': status.name, 'later': 1})));
        expect(p.providers[ProviderId.claude]!.status, status);
      }
      for (final entry in <Map<String, Object?>>[
        {'status': 'ok', 'fetchedAt': false},
        {'status': 'ok', 'fetchedAt': at.toIso8601String()},
        {'status': 'stale', 'plan': 'plus'},
        {'status': 'stale', 'plan': null},
        {'status': 'ok', 'windows': null},
      ]) {
        expect(
          decode(jsonEncode(j(entry))),
          isA<SyncPayloadUnreadable>(),
          reason: '$entry',
        );
      }
    });

    test('an upload from the future is not read, a clock a little off is', () {
      final text = encode([snap(ProviderId.claude)]);
      SyncPayloadResult at(Duration ago) => decode(text, now: up.subtract(ago));
      expect(at(const Duration(minutes: 5)), isA<SyncPayloadRead>());
      expect(at(const Duration(minutes: 6)), isA<SyncPayloadUnreadable>());
    });

    test('unknown providers and fields are skipped', () {
      final j = json(encode([snap(ProviderId.claude)]));
      j['later'] = {'a': 1};
      final providers = j['providers'] as Map<String, dynamic>;
      (providers['claude'] as Map)['later'] = 1;
      providers['nobody'] = {'status': 'ok', 'windows': <Object>[]};
      providers['deepseek'] = {'status': 'ok', 'windows': <Object>[]};
      expect(read(jsonEncode(j)).providers.keys, [ProviderId.claude]);
    });

    test('an unknown plan is not shown', () {
      final j = json(encode([snap(ProviderId.claude)]));
      final c = (j['providers'] as Map<String, dynamic>)['claude'] as Map;
      c['plan'] = 'evil';
      expect(read(jsonEncode(j)).providers[ProviderId.claude]!.plan, isNull);
    });
  });
}
