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

  SyncPayload read(String text) => switch (decodeSyncPayload(text)) {
    SyncPayloadRead(:final payload) => payload,
    final other => fail('not read: $other'),
  };

  Map<String, dynamic> json(String text) =>
      jsonDecode(text) as Map<String, dynamic>;

  test('round trip', () {
    final p = read(
      encodeSyncPayload([
        snap(ProviderId.claude),
        snap(ProviderId.codex, plan: 'plus', status: SnapshotStatus.stale),
      ], uploadedAt: up),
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
    final text = encodeSyncPayload([
      for (final s in SnapshotStatus.values) snap(ProviderId.claude, status: s),
      snap(ProviderId.antigravity, status: SnapshotStatus.error),
    ], uploadedAt: up);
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
    final text = encodeSyncPayload([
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
    ], uploadedAt: up);
    expect(json(text)['providers'], isEmpty);
    expect(text, isNot(contains('110')));
  });

  test('text from a provider never reaches the payload', () {
    const email = 'kim.minsu@example.com';
    final text = encodeSyncPayload([
      snap(
        ProviderId.claude,
        plan: email,
        windows: [
          UsageWindow(id: '7d:$email', label: '주간 · $email', usedPercent: 5),
          UsageWindow(id: 'org_0123456789abcdef', label: 'x', usedPercent: 1),
        ],
      ),
    ], uploadedAt: up);
    expect(text, isNot(contains('example.com')));
    expect(text, isNot(contains('kim.minsu')));
    expect(text, isNot(contains('0123456789abcdef')));
    final c = read(text).providers[ProviderId.claude]!;
    expect(c.plan, isNull);
    expect(c.windows.map((w) => w.label), ['주간 · 기타 한도', '기타 한도']);
  });

  test('status is one of a closed set', () {
    SyncStatus of(SnapshotStatus s, {bool values = true}) => read(
      encodeSyncPayload([
        snap(ProviderId.claude, status: s, windows: values ? null : const []),
      ], uploadedAt: up),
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
    final text = encodeSyncPayload([
      snap(ProviderId.claude, status: SnapshotStatus.stale, cached: true),
    ], uploadedAt: up);
    expect(text, isNot(contains('42')));
    final c = read(text).providers[ProviderId.claude]!;
    expect(c.status, SyncStatus.stale);
    expect(c.windows, isEmpty);
    expect(c.fetchedAt, isNull);
    expect(c.plan, isNull);
  });

  test('within 64 KiB whatever the providers send', () {
    final text = encodeSyncPayload([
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
    ], uploadedAt: up);
    expect(utf8.encode(text).length, lessThanOrEqualTo(syncPayloadMaxBytes));
    expect(read(text).providers, hasLength(4));
  });

  group('reading', () {
    test('a newer version is told apart, whatever else it holds', () {
      expect(
        decodeSyncPayload('{"version":2,"somethingElse":[1]}'),
        isA<SyncPayloadNewer>(),
      );
    });

    test('damage is unreadable, never an exception', () {
      final good = encodeSyncPayload([snap(ProviderId.claude)], uploadedAt: up);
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
          decodeSyncPayload(text),
          isA<SyncPayloadUnreadable>(),
          reason: text.length > 80 ? text.substring(0, 80) : text,
        );
      }
    });

    test('oversize counts bytes, also for a newer version', () {
      final text = '{"version":2,"x":"${'가' * 30000}"}';
      expect(text.length, lessThan(syncPayloadMaxBytes));
      expect(decodeSyncPayload(text), isA<SyncPayloadUnreadable>());
    });

    test('unknown providers and fields, and bad entries, are skipped', () {
      final j = json(
        encodeSyncPayload([snap(ProviderId.claude)], uploadedAt: up),
      );
      j['later'] = {'a': 1};
      final providers = j['providers'] as Map<String, dynamic>;
      (providers['claude'] as Map)['later'] = 1;
      providers['nobody'] = {'status': 'ok', 'windows': <Object>[]};
      providers['deepseek'] = {'status': 'ok', 'windows': <Object>[]};
      providers['codex'] = {'status': 'exploded', 'windows': <Object>[]};
      providers['antigravity'] = {'status': 'ok', 'windows': 'nope'};
      providers['opencodeGo'] = 3;
      expect(read(jsonEncode(j)).providers.keys, [ProviderId.claude]);
    });

    test('an unknown plan and long texts are not shown', () {
      final j = json(
        encodeSyncPayload([snap(ProviderId.claude)], uploadedAt: up),
      );
      final c = (j['providers'] as Map<String, dynamic>)['claude'] as Map;
      c['plan'] = 'evil';
      expect(read(jsonEncode(j)).providers[ProviderId.claude]!.plan, isNull);
      ((c['windows'] as List).first as Map)['label'] = 'x' * 65;
      expect(read(jsonEncode(j)).providers, isEmpty);
    });
  });
}
