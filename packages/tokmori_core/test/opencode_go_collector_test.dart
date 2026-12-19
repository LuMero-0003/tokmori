import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

/// A marker that must never leave the request header.
const marker = 'oc_sk_MARKER0123456789abcdef';

/// The documented example shape of GET /inference/go/v1/usage.
String usage({
  Object? rolling = const {
    'status': 'ok',
    'percent': 42,
    'resetsAt': '2026-12-19T15:00:00Z',
  },
  Object? weekly = const {
    'status': 'ok',
    'percent': 18,
    'resetsAt': '2026-12-21T00:00:00Z',
  },
  Object? monthly = const {
    'status': 'ok',
    'percent': 7,
    'resetsAt': '2027-01-10T08:30:00.000Z',
  },
}) => jsonEncode({
  'usage': {'rolling': ?rolling, 'weekly': ?weekly, 'monthly': ?monthly},
});

class _Keys implements OpenCodeGoKeySource {
  _Keys(this.key, {this.unreadable = false});
  String? key;
  bool unreadable;
  void Function()? onRead;
  int reads = 0;

  @override
  Future<({String? key, bool unreadable})> lookupKey({
    bool Function()? proceed,
  }) async {
    reads++;
    onRead?.call();
    if (proceed != null && !proceed()) return (key: null, unreadable: false);
    return (key: key, unreadable: unreadable);
  }
}

void main() {
  var now = DateTime.utc(2026, 12, 19, 12);

  group('parseOpenCodeGoUsage', () {
    test('the documented shape: three windows with fixed ids and labels', () {
      final w = parseOpenCodeGoUsage(usage())!;
      expect(w.map((e) => e.id), ['5h', '7d', '30d']);
      expect(w.map((e) => e.label), ['5시간', '주간', '월간']);
      expect(w.map((e) => e.duration), [
        const Duration(hours: 5),
        const Duration(days: 7),
        const Duration(days: 30),
      ]);
      expect(w.map((e) => e.usedPercent), [42, 18, 7]);
      expect(w[0].resetAt, DateTime.utc(2026, 12, 19, 15));
      expect(w[2].resetAt, DateTime.utc(2027, 1, 10, 8, 30));
    });

    test('rate-limited is a full window', () {
      final w = parseOpenCodeGoUsage(
        usage(
          weekly: {
            'status': 'rate-limited',
            'percent': 97,
            'resetsAt': '2026-12-21T00:00:00Z',
          },
        ),
      )!;
      expect(w[1].usedPercent, 100);
    });

    test('percent is clamped; non-numbers make the window unreadable', () {
      final w = parseOpenCodeGoUsage(
        usage(
          rolling: {
            'status': 'ok',
            'percent': 120,
            'resetsAt': '2026-12-19T15:00:00Z',
          },
          weekly: {
            'status': 'ok',
            'percent': '18',
            'resetsAt': '2026-12-21T00:00:00Z',
          },
          monthly: {
            'status': 'ok',
            'percent': -3.5,
            'resetsAt': '2027-01-10T08:30:00+09:00',
          },
        ),
      )!;
      expect(w.map((e) => e.id), ['5h', '30d']);
      expect(w.map((e) => e.usedPercent), [100, 0]);
      expect(w[1].resetAt, DateTime.utc(2027, 1, 9, 23, 30));
    });

    test('unknown status or a loose time: that window is left out', () {
      for (final bad in <Map<String, Object?>>[
        {'status': 'paused', 'percent': 1, 'resetsAt': '2026-12-19T15:00:00Z'},
        {'status': 'ok', 'percent': 1, 'resetsAt': '2026-12-19 15:00:00'},
        {'status': 'ok', 'percent': 1, 'resetsAt': '2026-12-19T15:00:00'},
        {'status': 'ok', 'percent': 1, 'resetsAt': '2026-13-19T15:00:00Z'},
        {'status': 'ok', 'percent': 1, 'resetsAt': '2026-02-30T15:00:00Z'},
        {'status': 'ok', 'percent': 1, 'resetsAt': '2026-12-19T24:00:00Z'},
        {'status': 'ok', 'percent': 1, 'resetsAt': 1766156400},
        {'status': 'ok', 'percent': 1},
        {'percent': 1, 'resetsAt': '2026-12-19T15:00:00Z'},
      ]) {
        final w = parseOpenCodeGoUsage(usage(rolling: bad))!;
        expect(w.map((e) => e.id), ['7d', '30d'], reason: '$bad');
      }
    });

    test('missing windows are tolerated; none readable is null', () {
      expect(
        parseOpenCodeGoUsage(usage(weekly: null, monthly: null))!.single.id,
        '5h',
      );
      expect(
        parseOpenCodeGoUsage(usage(rolling: null, weekly: null, monthly: 1)),
        isNull,
      );
      for (final body in [
        '',
        'null',
        '[]',
        '{}',
        '{"usage": []}',
        '{"usage": null}',
        'not json',
        '{"usage": {"rolling": {"status": "ok"',
      ]) {
        expect(parseOpenCodeGoUsage(body), isNull, reason: body);
      }
    });

    test('a huge body is refused unread', () {
      final big = usage().replaceFirst('{', '{"pad": "${'x' * 70000}", ');
      expect(parseOpenCodeGoUsage(big), isNull);
    });
  });

  group('key format', () {
    test('loose: printable ASCII without spaces, 1..512', () {
      expect(isPlausibleOpenCodeGoKey(marker), isTrue);
      expect(isPlausibleOpenCodeGoKey('svc-key-without-prefix'), isTrue);
      expect(isPlausibleOpenCodeGoKey('  $marker \n'), isTrue);
      expect(isPlausibleOpenCodeGoKey(''), isFalse);
      expect(isPlausibleOpenCodeGoKey('   '), isFalse);
      expect(isPlausibleOpenCodeGoKey('oc_sk_a b'), isFalse);
      expect(isPlausibleOpenCodeGoKey('oc_sk_한글'), isFalse);
      expect(isPlausibleOpenCodeGoKey('x' * 513), isFalse);
      expect(isPlausibleOpenCodeGoKey('x' * 512), isTrue);
    });
  });

  group('OpenCodeGoCollector', () {
    late List<http.Request> sent;
    late ConsentGate gate;

    setUp(() {
      sent = [];
      gate = ConsentGate()..set(true);
      now = DateTime.utc(2026, 12, 19, 12);
    });

    OpenCodeGoCollector collector(
      Future<http.Response> Function(http.Request) answer, {
      OpenCodeGoKeySource? keys,
    }) => OpenCodeGoCollector(
      client: MockClient((r) {
        sent.add(r);
        return answer(r);
      }),
      keys: keys ?? _Keys(marker),
      consent: gate,
      userAgent: 'tokenmori/0.3.1',
      clock: () => now,
    );

    void noMarker(ProviderSnapshot s) {
      final text = [
        s.toString(),
        jsonEncode(s.toJson()),
        s.message ?? '',
        for (final w in s.windows) ...[w.id, w.label, w.toString()],
      ].join('\n');
      expect(text, isNot(contains(marker)));
      expect(text, isNot(contains('MARKER')));
    }

    test(
      'asks only the documented URL with the key, our UA, no redirects',
      () async {
        final s = await collector((_) async => http.Response(usage(), 200))
            .collect();
        expect(s.status, SnapshotStatus.ok);
        expect(s.windows.map((w) => w.id), ['5h', '7d', '30d']);
        expect(s.plan, isNull);
        final r = sent.single;
        expect(r.method, 'GET');
        expect(r.url.toString(), 'https://opencode.ai/inference/go/v1/usage');
        expect(r.headers['Authorization'], 'Bearer $marker');
        expect(r.headers['User-Agent'], 'tokenmori/0.3.1');
        expect(r.followRedirects, isFalse);
        noMarker(s);
      },
    );

    test('off: nothing is read or sent', () async {
      gate.set(false);
      final keys = _Keys(marker);
      final s = await collector(
        (_) async => http.Response(usage(), 200),
        keys: keys,
      ).collect();
      expect(sent, isEmpty);
      expect(keys.reads, 0);
      expect(s.status, SnapshotStatus.needsLogin);
    });

    test('no key: 키가 필요해요, nothing sent', () async {
      final s = await collector(
        (_) async => http.Response(usage(), 200),
        keys: _Keys(null),
      ).collect();
      expect(sent, isEmpty);
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, openCodeGoNoKeyMessage);
    });

    test('a saved key that cannot be decrypted: 키를 다시 입력해 주세요', () async {
      final s = await collector(
        (_) async => http.Response(usage(), 200),
        keys: _Keys(null, unreadable: true),
      ).collect();
      expect(sent, isEmpty);
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, openCodeGoReenterMessage);
    });

    test('every failure path keeps the marker out and the last values', () async {
      final good = await collector((_) async => http.Response(usage(), 200))
          .collect();
      final cases = <int?, (SnapshotStatus, String)>{
        401: (SnapshotStatus.rejected, openCodeGoRejectedMessage),
        403: (SnapshotStatus.needsLogin, openCodeGoNotSubscribedMessage),
        429: (SnapshotStatus.stale, openCodeGoRetryMessage),
        500: (SnapshotStatus.stale, openCodeGoRetryMessage),
        302: (SnapshotStatus.stale, openCodeGoRetryMessage),
      };
      for (final e in cases.entries) {
        final s = await collector(
          (_) async => http.Response(
            '{"type":"error","error":{"type":"EntitlementError","message":"$marker"}}',
            e.key!,
            headers: {'location': 'https://example.com/$marker'},
          ),
        ).collect(previous: good);
        expect(s.status, e.value.$1, reason: '${e.key}');
        expect(s.message, e.value.$2, reason: '${e.key}');
        expect(s.windows, good.windows, reason: 'kept: ${e.key}');
        noMarker(s);
      }
      // A 200 with a body that is not usage.
      final odd = await collector(
        (_) async => http.Response('{"echo":"$marker"}', 200),
      ).collect();
      expect(odd.status, SnapshotStatus.error);
      expect(odd.message, openCodeGoUnreadableMessage);
      noMarker(odd);
      // A network failure.
      final down = await collector(
        (_) async => throw http.ClientException('fail $marker'),
      ).collect();
      expect(down.status, SnapshotStatus.stale);
      noMarker(down);
    });

    test('401 backs off for the same key, a new key asks at once', () async {
      final keys = _Keys(marker);
      final c = collector((_) async => http.Response('', 401), keys: keys);
      expect((await c.collect()).status, SnapshotStatus.rejected);
      now = now.add(const Duration(minutes: 29));
      expect((await c.collect()).status, SnapshotStatus.rejected);
      expect(sent, hasLength(1));
      now = now.add(const Duration(minutes: 2));
      await c.collect();
      expect(sent, hasLength(2));
      keys.key = '${marker}2';
      await c.collect();
      expect(sent, hasLength(3));
    });

    test('403 re-checks slowly (60 minutes)', () async {
      final c = collector((_) async => http.Response('', 403));
      expect((await c.collect()).message, openCodeGoNotSubscribedMessage);
      now = now.add(const Duration(minutes: 59));
      expect((await c.collect()).message, openCodeGoNotSubscribedMessage);
      expect(sent, hasLength(1));
      now = now.add(const Duration(minutes: 2));
      await c.collect();
      expect(sent, hasLength(2));
    });

    test('turned off while the key is read: nothing is sent', () async {
      final keys = _Keys(marker);
      keys.onRead = () => gate.set(false);
      final s = await collector(
        (_) async => http.Response(usage(), 200),
        keys: keys,
      ).collect();
      expect(sent, isEmpty);
      expect(s.status, SnapshotStatus.needsLogin);
    });

    test('a new generation while asking aborts and drops the answer', () async {
      final answer = Completer<http.Response>();
      final c = collector((_) => answer.future);
      final f = c.collect();
      await Future<void>.delayed(Duration.zero);
      // Key replaced or deleted: off and on again.
      gate
        ..set(false)
        ..set(true);
      answer.complete(http.Response(usage(), 200));
      final s = await f;
      expect(s.status, isNot(SnapshotStatus.ok));
      expect(s.windows, isEmpty);
    });

    test('checkOpenCodeGoKey: one request, one verdict', () async {
      Future<OpenCodeGoCheck> check(int code) => checkOpenCodeGoKey(
        MockClient((r) async {
          sent.add(r);
          return http.Response(usage(), code);
        }),
        marker,
        userAgent: 'tokenmori/0.3.1',
      );
      expect(await check(200), OpenCodeGoCheck.connected);
      expect(await check(401), OpenCodeGoCheck.rejected);
      expect(await check(403), OpenCodeGoCheck.notSubscribed);
      expect(await check(429), OpenCodeGoCheck.failed);
      expect(await check(500), OpenCodeGoCheck.failed);
      expect(sent, hasLength(5));
      expect(
        await checkOpenCodeGoKey(
          MockClient((_) async => http.Response('{}', 200)),
          marker,
          userAgent: 'x',
        ),
        OpenCodeGoCheck.failed,
      );
    });
  });

  group('window ids', () {
    test('월간 is known to the statistics', () {
      expect(safeWindow('30d'), (id: '30d', label: '월간'));
      expect(windowLength('30d'), const Duration(days: 30));
    });
  });
}
