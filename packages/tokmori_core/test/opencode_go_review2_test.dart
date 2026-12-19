// Regressions for docs/reviews/2026-12-19-0.3.1-review2-gpt.md (I-1, I-2,
// M-5): per-key waits, the shared request's lifetime, key identity.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

const keyA = 'oc_sk_SAVED_A_0123456789';
const keyB = 'oc_sk_CANDIDATE_B_012345';

String usage(int percent) => jsonEncode({
  'usage': {
    'rolling': {
      'status': 'ok',
      'percent': percent,
      'resetsAt': '2026-12-19T15:00:00Z',
    },
  },
});

class _Keys implements OpenCodeGoKeySource {
  _Keys(this.key);
  String? key;
  @override
  Future<OpenCodeGoKey> lookupKey({bool Function()? proceed}) async {
    if (proceed != null && !proceed()) return const OpenCodeGoKey.none();
    return OpenCodeGoKey(key);
  }
}

/// A server that answers per key (by the Authorization header); an answer
/// left null waits on [hold] for that key.
class _Server {
  final answers = <String, int>{};
  final holds = <String, Completer<http.Response>>{};
  final sent = <String>[];
  final aborted = <String>[];

  late final client = MockClient.streaming((r, _) async {
    final key = r.headers['Authorization']!.substring('Bearer '.length);
    sent.add(key);
    (r as http.Abortable).abortTrigger?.then((_) => aborted.add(key));
    final code = answers[key];
    final res = code != null
        ? http.Response(code == 200 ? usage(10) : '', code)
        : await (holds[key] ??= Completer<http.Response>()).future;
    return http.StreamedResponse(Stream.value(res.bodyBytes), res.statusCode);
  });
}

void main() {
  late _Server server;
  late ConsentGate gate;
  late _Keys keys;
  var now = DateTime.utc(2026, 12, 19, 12);

  setUp(() {
    server = _Server();
    gate = ConsentGate()..set(true);
    keys = _Keys(keyA);
    now = DateTime.utc(2026, 12, 19, 12);
  });

  OpenCodeGoCollector make() => OpenCodeGoCollector(
    client: server.client,
    keys: keys,
    consent: gate,
    userAgent: 'tokenmori/test',
    clock: () => now,
  );

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  group('I-1: each key keeps its own wait', () {
    test(
      'checking another key, refused or working, leaves A waiting',
      () async {
        final c = make();
        server.answers[keyA] = 403;
        expect((await c.collect()).message, openCodeGoNotSubscribedMessage);
        server.answers[keyB] = 401;
        expect(await c.check(keyB), OpenCodeGoCheck.rejected);
        server.answers['${keyB}2'] = 200;
        expect(await c.check('${keyB}2'), OpenCodeGoCheck.connected);
        // The dialog was closed without saving: A is still the key.
        expect((await c.collect()).message, openCodeGoNotSubscribedMessage);
        expect(server.sent.where((k) => k == keyA), hasLength(1));
      },
    );

    test('a refused key is not asked again by a repeated check', () async {
      final c = make();
      server.answers[keyB] = 401;
      expect(await c.check(keyB), OpenCodeGoCheck.rejected);
      expect(await c.check(keyB), OpenCodeGoCheck.rejected);
      server.answers['${keyB}x'] = 403;
      expect(await c.check('${keyB}x'), OpenCodeGoCheck.notSubscribed);
      expect(await c.check('${keyB}x'), OpenCodeGoCheck.notSubscribed);
      expect(server.sent, [keyB, '${keyB}x']);
      now = now.add(const Duration(minutes: 61));
      await c.check(keyB);
      expect(server.sent, hasLength(3), reason: 'asked again after the wait');
    });
  });

  group('I-2: the shared request lives while anyone waits for it', () {
    test(
      'a poll that joined a check survives the check being cancelled',
      () async {
        final c = make();
        final cancel = Completer<void>();
        final checking = c.check(keyA, cancel: cancel.future);
        await settle();
        final polling = c.collect();
        await settle();
        cancel.complete();
        expect(await checking, OpenCodeGoCheck.failed);
        expect(server.aborted, isEmpty, reason: 'the poll still waits');
        server.holds[keyA]!.complete(http.Response(usage(33), 200));
        final s = await polling;
        expect(s.status, SnapshotStatus.ok);
        expect(server.sent, hasLength(1));
      },
    );

    test('a check that joined a poll can be cancelled on its own', () async {
      final c = make();
      final polling = c.collect();
      await settle();
      final cancel = Completer<void>();
      final checking = c.check(keyA, cancel: cancel.future);
      await settle();
      cancel.complete();
      expect(await checking, OpenCodeGoCheck.failed);
      expect(server.aborted, isEmpty);
      server.holds[keyA]!.complete(http.Response(usage(33), 200));
      expect((await polling).status, SnapshotStatus.ok);
    });

    test('the last one to leave aborts the request', () async {
      final c = make();
      final cancel = Completer<void>();
      final checking = c.check(keyA, cancel: cancel.future);
      await settle();
      cancel.complete();
      await checking;
      await settle();
      expect(server.aborted, [keyA]);
    });

    test('a poll after off and on does not join the old poll', () async {
      final c = make();
      final first = c.collect();
      await settle();
      gate
        ..set(false)
        ..set(true);
      final second = c.collect();
      await settle();
      expect(server.sent, [keyA, keyA], reason: 'a fresh request');
      expect(server.aborted, [keyA], reason: 'the old one is aborted');
      server.holds[keyA]!.complete(http.Response(usage(5), 200));
      expect((await first).status, isNot(SnapshotStatus.ok));
      expect((await second).status, SnapshotStatus.ok);
    });

    test('a cancelled check changes nothing shared', () async {
      final c = make();
      final cancel = Completer<void>();
      final checking = c.check(keyA, cancel: cancel.future);
      await settle();
      cancel.complete();
      await checking;
      // The request could not be aborted in time and still answers.
      server.holds[keyA]!.complete(http.Response(usage(5), 200));
      await settle();
      await c.collect();
      expect(server.sent, [
        keyA,
        keyA,
      ], reason: 'no reuse of a cancelled check');

      final c2 = make();
      server.holds.clear();
      server.sent.clear();
      final cancel2 = Completer<void>();
      final refused = c2.check(keyB, cancel: cancel2.future);
      await settle();
      cancel2.complete();
      await refused;
      server.holds[keyB]!.complete(http.Response('', 401));
      await settle();
      server.answers[keyB] = 200;
      expect(
        await c2.check(keyB),
        OpenCodeGoCheck.connected,
        reason: 'no wait from a cancelled check',
      );
    });
  });

  group('M-5: keys are told apart by more than hashCode', () {
    // Found by search: two keys with the same String.hashCode in the VM.
    const x = 'oc_sk_COLLIDE_50045';
    const y = 'oc_sk_COLLIDE_66869';

    test('the pair really collides', () {
      expect(x.hashCode, y.hashCode);
    });

    test('a wait for one is not a wait for the other', () async {
      final c = make();
      server.answers[x] = 401;
      server.answers[y] = 200;
      expect(await c.check(x), OpenCodeGoCheck.rejected);
      expect(await c.check(y), OpenCodeGoCheck.connected);
    });

    test("one key's check result is not the other's snapshot", () async {
      final c = make();
      server.answers[x] = 200;
      server.answers[y] = 403;
      keys.key = y;
      expect(await c.check(x), OpenCodeGoCheck.connected);
      expect((await c.collect()).message, openCodeGoNotSubscribedMessage);
      expect(server.sent, [x, y]);
    });
  });
}
