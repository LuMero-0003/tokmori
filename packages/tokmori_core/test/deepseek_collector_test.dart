import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/temp_tree.dart';

/// A marker that must never leave the request header.
const marker = 'sk-MARKER-0123456789abcdef';

/// The documented example of GET /user/balance.
const docExample = '''
{
  "is_available": true,
  "balance_infos": [
    {
      "currency": "CNY",
      "total_balance": "110.00",
      "granted_balance": "10.00",
      "topped_up_balance": "100.00"
    }
  ]
}
''';

void main() {
  final now = DateTime.utc(2026, 12, 19, 12);
  late Directory home;

  setUp(() => home = Directory.systemTemp.createTempSync('tokmori_ds_'));
  tearDown(() => deleteTempTree(home));

  void claudeSettings(Map<String, Object?> env) {
    final dir = Directory(p.join(home.path, '.claude'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'settings.json'))
        .writeAsStringSync(jsonEncode({'model': 'x', 'env': env}));
  }

  void codexToml(String text) {
    final dir = Directory(p.join(home.path, '.codex'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'config.toml')).writeAsStringSync(text);
  }

  DeepSeekKeySource keys([Map<String, String> env = const {}]) =>
      DeepSeekKeySource(
        homeDir: home.path,
        hasVariable: env.containsKey,
        readVariable: (n) => env[n],
      );

  group('parseDeepSeekBalance', () {
    test('the documented example', () {
      final r = parseDeepSeekBalance(docExample)!;
      expect(r.available, isTrue);
      expect(r.balances, [
        const Balance(
          currency: BalanceCurrency.cny,
          total: '110.00',
          granted: '10.00',
          toppedUp: '100.00',
        ),
      ]);
    });

    String one(Object? entry, {bool available = true}) => jsonEncode({
      'is_available': available,
      'extra': {'a': 1},
      'balance_infos': [entry],
    });

    test('unknown fields are ignored; only documented strings count', () {
      final r = parseDeepSeekBalance(
        one({
          'currency': 'USD',
          'total_balance': '5',
          'granted_balance': '0',
          'topped_up_balance': '5.5',
          'new_field': 'x',
        }, available: false),
      )!;
      expect(r.available, isFalse);
      expect(r.balances.single.currency, BalanceCurrency.usd);
      expect(r.balances.single.total, '5');
      expect(r.balances.single.toppedUp, '5.5');
      for (final bad in [
        // Numbers instead of decimal strings: not the documented form.
        {
          'currency': 'USD',
          'total_balance': 5,
          'granted_balance': 0,
          'topped_up_balance': 5,
        },
        // An unknown currency, too many digits or decimals.
        {
          'currency': 'EUR',
          'total_balance': '1',
          'granted_balance': '0',
          'topped_up_balance': '1',
        },
        {
          'currency': 'CNY',
          'total_balance': '1234567890123',
          'granted_balance': '0',
          'topped_up_balance': '1',
        },
        {
          'currency': 'CNY',
          'total_balance': '1.12345',
          'granted_balance': '0',
          'topped_up_balance': '1',
        },
        {'currency': 'CNY', 'total_balance': 'abc'},
        'nope',
      ]) {
        expect(
          parseDeepSeekBalance(one(bad))!.balances,
          isEmpty,
          reason: '$bad',
        );
      }
    });

    test('odd shapes are unreadable', () {
      Map<String, Object?> entry(String currency) => {
        'currency': currency,
        'total_balance': '1.00',
        'granted_balance': '0.00',
        'topped_up_balance': '1.00',
      };
      expect(
        parseDeepSeekBalance(
          jsonEncode({
            'is_available': true,
            'balance_infos': [entry('CNY'), entry('USD')],
          }),
        )!.balances,
        hasLength(2),
      );
      for (final bad in [
        'not json',
        '[]',
        '{}',
        '{"is_available": "yes", "balance_infos": []}',
        '{"is_available": true, "balance_infos": {}}',
        // More entries than currencies, or one currency twice.
        jsonEncode({
          'is_available': true,
          'balance_infos': [entry('CNY'), entry('USD'), entry('CNY')],
        }),
        jsonEncode({
          'is_available': true,
          'balance_infos': [entry('CNY'), entry('CNY')],
        }),
      ]) {
        expect(parseDeepSeekBalance(bad), isNull, reason: bad);
      }
      // Readable but nothing in it: the collector says "못 읽었어요".
      expect(
        parseDeepSeekBalance('{"is_available": true, "balance_infos": []}')!
            .balances,
        isEmpty,
      );
    });

    test('scientific notation is refused, a negative balance is kept', () {
      final r = parseDeepSeekBalance(
        jsonEncode({
          'is_available': true,
          'balance_infos': [
            {
              'currency': 'USD',
              'total_balance': '1e400',
              'granted_balance': '0',
              'topped_up_balance': '0',
            },
            {
              'currency': 'CNY',
              'total_balance': '-1.00',
              'granted_balance': '0',
              'topped_up_balance': '0',
            },
          ],
        }),
      )!;
      // A negative balance is a real state (debt); scientific notation
      // is not a documented decimal string.
      expect(r.balances.map((b) => b.total), ['-1.00']);
    });
  });

  group('key discovery', () {
    test('Claude Code settings only with a DeepSeek base URL', () async {
      claudeSettings({
        'ANTHROPIC_BASE_URL': 'https://api.deepseek.com/anthropic',
        'ANTHROPIC_AUTH_TOKEN': marker,
      });
      expect(await keys().readKey(), marker);
      expect(await keys().hasHint(), DeepSeekHint.found);

      claudeSettings({
        'ANTHROPIC_BASE_URL': 'https://api.deepseek.com.evil.example/',
        'ANTHROPIC_AUTH_TOKEN': marker,
      });
      expect(await keys().readKey(), isNull);
      expect(await keys().hasHint(), DeepSeekHint.none);

      // No base URL: an Anthropic key is never taken for DeepSeek.
      claudeSettings({'ANTHROPIC_API_KEY': marker});
      expect(await keys().readKey(), isNull);

      claudeSettings({
        'ANTHROPIC_BASE_URL': 'https://API.DEEPSEEK.COM',
        'ANTHROPIC_API_KEY': marker,
      });
      expect(await keys().readKey(), marker);
    });

    test('Codex config: the deepseek provider table only', () async {
      codexToml('''
model = "deepseek-flash"
model_provider = "deepseek"

[model_providers.other]
experimental_bearer_token = "not-this-one"
base_url = "https://api.deepseek.com/"

[model_providers.deepseek]
name = "deepseek"
base_url = "https://api.deepseek.com/"   # trailing comment
wire_api = "responses"
experimental_bearer_token = "$marker"

[desktop]
experimental_bearer_token = "nor-this"
''');
      expect(await keys().readKey(), marker);
      expect(await keys().hasHint(), DeepSeekHint.found);
    });

    test('Codex config: literal strings; no escapes in a key', () async {
      codexToml('''
[model_providers.deepseek]
base_url = 'https://api.deepseek.com'
experimental_bearer_token = '$marker'
''');
      expect(await keys().readKey(), marker);
      // A token that is not plain ASCII refuses the file rather than guess.
      for (final token in [r'sk-lit\no-escape', r'sk-a\"b']) {
        codexToml('''
[model_providers.deepseek]
base_url = "https://api.deepseek.com/"
experimental_bearer_token = "$token"
''');
        expect(await keys().readKey(), isNull, reason: token);
      }
    });

    test('Codex config: another host is never used', () async {
      codexToml('''
[model_providers.deepseek]
base_url = "https://proxy.example.com/v1"
experimental_bearer_token = "$marker"
''');
      expect(await keys().readKey(), isNull);
      // Not a DeepSeek setup that could be used: no offer either.
      expect(await keys().hasHint(), DeepSeekHint.none);
    });

    test('a fake table inside a multi-line string gives no key', () async {
      codexToml('''
[model_providers.deepseek]
base_url = "https://other-provider.example"
experimental_bearer_token = "OTHER_PROVIDER_SECRET"

notes = """
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
"""
''');
      expect(await keys().readKey(), isNull);
    });

    test('environment', () async {
      expect(await keys({'DEEPSEEK_API_KEY': marker}).readKey(), marker);
      expect(
        await keys({'DEEPSEEK_API_KEY': marker}).hasHint(),
        DeepSeekHint.found,
      );
      expect(await keys({'ANTHROPIC_AUTH_TOKEN': marker}).readKey(), isNull);
      expect(
        await keys({
          'ANTHROPIC_BASE_URL': 'https://api.deepseek.com/anthropic',
          'ANTHROPIC_AUTH_TOKEN': marker,
        }).readKey(),
        marker,
      );
      expect(await keys().hasHint(), DeepSeekHint.none);
      expect(await keys().readKey(), isNull);
    });

    test('order: Claude settings, then Codex, then the environment', () async {
      codexToml('''
[model_providers.deepseek]
base_url = "https://api.deepseek.com/"
experimental_bearer_token = "from-codex"
''');
      expect(
        await keys({'DEEPSEEK_API_KEY': 'from-env'}).readKey(),
        'from-codex',
      );
      claudeSettings({
        'ANTHROPIC_BASE_URL': 'https://api.deepseek.com/anthropic',
        'ANTHROPIC_AUTH_TOKEN': 'from-claude',
      });
      expect(
        await keys({'DEEPSEEK_API_KEY': 'from-env'}).readKey(),
        'from-claude',
      );
    });

    test('a config file over the size cap is not read', () async {
      claudeSettings({
        'ANTHROPIC_BASE_URL': 'https://api.deepseek.com/anthropic',
        'ANTHROPIC_AUTH_TOKEN': marker,
        'PAD': 'x' * maxConfigBytes,
      });
      expect(await keys().readKey(), isNull);
      expect(await keys().hasHint(), DeepSeekHint.none);
    });

    test('broken files never throw', () async {
      Directory(p.join(home.path, '.claude')).createSync();
      File(p.join(home.path, '.claude', 'settings.json'))
          .writeAsStringSync('{not json');
      codexToml('[model_providers.deepseek\nexperimental_bearer_token = "x');
      expect(await keys().readKey(), isNull);
      // Present but not understood: declined, not "nothing there".
      expect(await keys().hasHint(), DeepSeekHint.declined);
    });

    test('nothing is ever written', () async {
      claudeSettings({
        'ANTHROPIC_BASE_URL': 'https://api.deepseek.com/anthropic',
        'ANTHROPIC_AUTH_TOKEN': marker,
      });
      final before = {
        for (final f in home.listSync(recursive: true).whereType<File>())
          f.path: f.readAsStringSync(),
      };
      await keys().readKey();
      await keys().hasHint();
      final after = {
        for (final f in home.listSync(recursive: true).whereType<File>())
          f.path: f.readAsStringSync(),
      };
      expect(after, before);
    });
  });

  group('DeepSeekCollector', () {
    late List<http.Request> sent;
    late ConsentGate gate;

    setUp(() {
      sent = [];
      gate = ConsentGate()..set(true);
    });

    DeepSeekCollector collector(
      Future<http.Response> Function(http.Request r) answer, {
      Map<String, String> env = const {'DEEPSEEK_API_KEY': marker},
    }) => DeepSeekCollector(
      client: MockClient((r) {
        sent.add(r);
        return answer(r);
      }),
      keys: keys(env),
      consent: gate,
      clock: () => now,
    );

    final previous = ProviderSnapshot(
      provider: ProviderId.deepseek,
      windows: const [],
      fetchedAt: DateTime.utc(2026, 12, 19, 11),
      status: SnapshotStatus.ok,
      balances: const [
        Balance(
          currency: BalanceCurrency.cny,
          total: '9.00',
          granted: '0',
          toppedUp: '9.00',
        ),
      ],
      balanceAvailable: true,
    );

    test('asks exactly api.deepseek.com with the bearer key', () async {
      final s = await collector((_) async => http.Response(docExample, 200))
          .collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.windows, isEmpty);
      expect(s.balances.single.total, '110.00');
      expect(s.balanceAvailable, isTrue);
      expect(s.fetchedAt, now);
      final r = sent.single;
      expect(r.url.toString(), 'https://api.deepseek.com/user/balance');
      expect(r.method, 'GET');
      expect(r.headers['Authorization'], 'Bearer $marker');
      expect(r.followRedirects, isFalse);
    });

    test('no consent: no key is read, nothing is sent', () async {
      gate.set(false);
      final s = await collector((_) async => http.Response(docExample, 200))
          .collect();
      expect(sent, isEmpty);
      expect(s.status, SnapshotStatus.needsLogin);
    });

    test('no key: needs a key, nothing is sent', () async {
      final s = await collector(
        (_) async => http.Response(docExample, 200),
        env: const {},
      ).collect();
      expect(sent, isEmpty);
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, contains('키를 찾지 못했어요'));
    });

    test('statuses', () async {
      Future<ProviderSnapshot> withCode(int code, [String body = '']) =>
          collector((_) async => http.Response(body, code))
              .collect(previous: previous);

      final rejected = await withCode(401);
      expect(rejected.status, SnapshotStatus.rejected);
      expect(rejected.message, '키가 거절됐어요');

      final poor = await withCode(402);
      expect(poor.status, SnapshotStatus.ok);
      expect(poor.balanceAvailable, isFalse);
      expect(poor.balances, previous.balances);

      for (final code in [429, 500, 503]) {
        final s = await withCode(code);
        expect(s.status, SnapshotStatus.stale, reason: '$code');
        expect(s.balances, previous.balances);
        expect(s.fetchedAt, previous.fetchedAt);
        expect(s.message, '잠시 후 다시 시도해요');
      }

      final odd = await withCode(200, '{"surprise": 1}');
      expect(odd.status, SnapshotStatus.error);
      expect(odd.balances, previous.balances);

      final empty = await withCode(
        200,
        '{"is_available": true, "balance_infos": []}',
      );
      expect(empty.status, SnapshotStatus.error);

      final insufficient = await withCode(
        200,
        '{"is_available": false, "balance_infos": []}',
      );
      expect(insufficient.status, SnapshotStatus.ok);
      expect(insufficient.balanceAvailable, isFalse);
    });

    test('a valid response echoing the key shows nothing of it', () async {
      final s = await collector(
        (_) async => http.Response(
          jsonEncode({
            'is_available': true,
            'balance_infos': [
              {
                'currency': marker,
                'total_balance': '1.00',
                'granted_balance': '0',
                'topped_up_balance': '1.00',
              },
            ],
          }),
          200,
        ),
      ).collect();
      expect(s.toString(), isNot(contains('MARKER')));
      expect(jsonEncode(s.toJson()), isNot(contains('MARKER')));
      expect(s.status, SnapshotStatus.error);
    });

    test('an amount equal to the key is dropped (second layer)', () async {
      const numericKey = '123456789012';
      final s = await collector(
        (_) async => http.Response(
          jsonEncode({
            'is_available': true,
            'balance_infos': [
              {
                'currency': 'CNY',
                'total_balance': numericKey,
                'granted_balance': '0',
                'topped_up_balance': numericKey,
              },
            ],
          }),
          200,
        ),
        env: const {'DEEPSEEK_API_KEY': numericKey},
      ).collect();
      expect(s.status, SnapshotStatus.error);
      expect(s.toString(), isNot(contains(numericKey)));
    });

    test('no consent: the key source is never asked', () async {
      gate.set(false);
      final counting = CountingKeys(home.path);
      final s = await DeepSeekCollector(
        client: MockClient((r) async => http.Response(docExample, 200)),
        keys: counting,
        consent: gate,
      ).collect();
      expect(counting.reads, 0);
      expect(s.status, SnapshotStatus.needsLogin);
    });

    test('turned off while the key was read: nothing is sent', () async {
      final counting = CountingKeys(home.path, onRead: () => gate.set(false));
      final s = await DeepSeekCollector(
        client: MockClient((r) async {
          sent.add(r);
          return http.Response(docExample, 200);
        }),
        keys: counting,
        consent: gate,
      ).collect();
      expect(counting.reads, 1);
      expect(sent, isEmpty);
      expect(s.status, SnapshotStatus.needsLogin);
    });

    test('a redirect is not followed', () async {
      final s = await collector(
        (_) async => http.Response(
          '',
          302,
          headers: {'location': 'https://evil.example/'},
        ),
      ).collect(previous: previous);
      expect(sent, hasLength(1));
      expect(s.status, SnapshotStatus.stale);
    });

    test('the key appears nowhere but in the request header', () async {
      final answers = <Future<http.Response> Function(http.Request)>[
        (_) async => http.Response('', 401),
        (_) async => http.Response('', 402),
        (_) async => http.Response('', 500),
        (_) async => http.Response('{bad', 200),
        (_) async => http.Response('echo $marker', 200),
        (_) async => throw http.ClientException('failed $marker'),
        (_) async => throw StateError('boom $marker'),
        (_) async => throw const SocketException('down'),
      ];
      final printed = <String>[];
      for (final answer in answers) {
        for (final prev in [null, previous]) {
          final s = await runZonedPrint(
            () => collector(answer).collect(previous: prev),
            printed,
          );
          final text = [
            s.toString(),
            jsonEncode(s.toJson()),
            s.message ?? '',
          ].join('\n');
          expect(text, isNot(contains(marker)));
          expect(text, isNot(contains('MARKER')));
        }
      }
      expect(printed.join('\n'), isNot(contains('MARKER')));
    });
  });

  group('second review, exact inputs', () {
    String usd(String amount) => jsonEncode({
      'is_available': true,
      'balance_infos': [
        {
          'currency': 'USD',
          'total_balance': amount,
          'granted_balance': '0',
          'topped_up_balance': amount,
        },
      ],
    });

    DeepSeekCollector withKey(
      String key,
      Future<http.Response> Function(http.Request) answer,
    ) => DeepSeekCollector(
      client: MockClient(answer),
      keys: keys({'DEEPSEEK_API_KEY': key}),
      consent: ConsentGate()..set(true),
      clock: () => now,
    );

    test('I4-A: an amount that rounds to a key fragment is dropped', () async {
      final s = await withKey(
        'sk-abcdef12345678abcd',
        (_) async => http.Response(usd('12345677.99'), 200),
      ).collect();
      expect(s.status, SnapshotStatus.error);
      expect(s.balances, isEmpty);
    });

    test('I4-B: an error keeps no balance that carries the key', () async {
      final prev = ProviderSnapshot(
        provider: ProviderId.deepseek,
        windows: const [],
        fetchedAt: DateTime.utc(2026, 12, 19, 11),
        status: SnapshotStatus.ok,
        balances: const [
          Balance(
            currency: BalanceCurrency.usd,
            total: '12345678',
            granted: '0',
            toppedUp: '12345678',
          ),
        ],
        balanceAvailable: true,
      );
      final s = await withKey(
        'sk-12345678-abc',
        (_) async => http.Response('', 402),
      ).collect(previous: prev);
      expect(s.status, SnapshotStatus.error);
      expect(s.balances, isEmpty);
      expect(s.toString(), isNot(contains('12345678')));
    });

    test('M2: a key containing "deepseek" does not hide a balance', () async {
      final s = await withKey(
        'sk-deepseek-ABC',
        (_) async => http.Response(usd('1.50'), 200),
      ).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.balances.single.total, '1.50');
    });

    test('I3-A: once turned off, no further key source is read', () async {
      final gate = ConsentGate()..set(true);
      final asked = <String>[];
      final source = _ReportingKeys(
        home.path,
        onStart: () => gate.set(false),
        asked: asked,
      );
      final sent = <http.Request>[];
      await DeepSeekCollector(
        client: MockClient((r) async {
          sent.add(r);
          return http.Response(docExample, 200);
        }),
        keys: source,
        consent: gate,
      ).collect();
      expect(asked, isEmpty);
      expect(sent, isEmpty);
    });

    test('I3-B: ON, OFF, ON quickly sends only the new request', () async {
      final consent = ConsentGate()..set(true);
      final gate = Completer<void>();
      final sent = <String>[];
      final client = MockClient((r) async {
        sent.add(r.headers['Authorization']!);
        return http.Response(docExample, 200);
      });
      final old = DeepSeekCollector(
        client: client,
        keys: _GatedKeys(home.path, 'OLD', gate.future),
        consent: consent,
      ).collect();
      await Future<void>.delayed(Duration.zero);
      consent.set(false); // OFF
      consent.set(true); // ON again, with a fresh consent
      final fresh = DeepSeekCollector(
        client: client,
        keys: _GatedKeys(home.path, 'NEW', Future.value()),
        consent: consent,
      ).collect();
      gate.complete();
      await Future.wait([old, fresh]);
      expect(sent, ['Bearer NEW']);
    });

    test('I3: withdrawn during the request: aborted, answer dropped', () async {
      final consent = ConsentGate()..set(true);
      final answered = Completer<void>();
      final collecting = DeepSeekCollector(
        client: MockClient((r) async {
          await answered.future;
          return http.Response(docExample, 200);
        }),
        keys: keys({'DEEPSEEK_API_KEY': marker}),
        consent: consent,
      ).collect();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      consent.set(false);
      answered.complete();
      final s = await collecting;
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.balances, isEmpty);
    });

    test('ConsentGate generations', () {
      final g = ConsentGate();
      expect(g.take(), isNull);
      g.set(true);
      final first = g.take()!;
      expect(first.valid, isTrue);
      var withdrawn = false;
      first.withdrawn.then((_) => withdrawn = true);
      g
        ..set(false)
        ..set(true);
      expect(first.valid, isFalse);
      expect(g.take()!.valid, isTrue);
      return Future<void>.delayed(Duration.zero, () {
        expect(withdrawn, isTrue);
      });
    });

    test('URL gate: userinfo and other ports are refused', () async {
      for (final url in [
        'https://evil.tld@api.deepseek.com',
        'https://api.deepseek.com:8443',
      ]) {
        claudeSettings({
          'ANTHROPIC_BASE_URL': url,
          'ANTHROPIC_AUTH_TOKEN': marker,
        });
        expect(await keys().readKey(), isNull, reason: url);
      }
      claudeSettings({
        'ANTHROPIC_BASE_URL': 'https://api.deepseek.com:443/anthropic',
        'ANTHROPIC_AUTH_TOKEN': marker,
      });
      expect(await keys().readKey(), marker);
    });
  });

  group('third review, exact inputs', () {
    DeepSeekCollector withKey(
      String key,
      Future<http.Response> Function(http.Request) answer, {
      Map<String, String>? env,
    }) => DeepSeekCollector(
      client: MockClient(answer),
      keys: keys(env ?? {'DEEPSEEK_API_KEY': key}),
      consent: ConsentGate()..set(true),
      clock: () => now,
    );

    String body(List<Map<String, Object?>> infos) =>
        jsonEncode({'is_available': true, 'balance_infos': infos});

    test('I3: odd URL forms are declined without exceptions', () async {
      for (final url in [
        'https://api.deepseek.com:0x1bb',
        'https://api.deepseek.com:+443',
        'https://@api.deepseek.com',
        r'https:\\api.deepseek.com',
        'https://api.deepseek.com:18446744073709552059',
        'https://%61pi.deepseek.com',
        'https://api.deepseek.com:',
        'https://api.deepseek.com?x=1',
        'https://api.deepseek.com#x',
      ]) {
        claudeSettings({
          'ANTHROPIC_BASE_URL': url,
          'ANTHROPIC_AUTH_TOKEN': marker,
        });
        expect(await keys().readKey(), isNull, reason: url);
        expect(await keys().hasHint(), isNot(DeepSeekHint.found), reason: url);
        expect(
          await keys({
            'ANTHROPIC_BASE_URL': url,
            'ANTHROPIC_AUTH_TOKEN': marker,
          }).readKey(),
          isNull,
          reason: 'env $url',
        );
      }
    });

    test(
      'M1: a fragment with the currency sign, as shown, is caught',
      () async {
        final s = await withKey(
          r'sk-$1234567X',
          (_) async => http.Response(
            body([
              {
                'currency': 'USD',
                'total_balance': '1234567',
                'granted_balance': '0',
                'topped_up_balance': '0',
              },
            ]),
            200,
          ),
        ).collect();
        expect(s.status, SnapshotStatus.error);
        expect(s.balances, isEmpty);
      },
    );

    test(
      'M1: a rounding the app never shows does not hide a balance',
      () async {
        final s = await withKey(
          'sk-12345678-X',
          (_) async => http.Response(
            body([
              {
                'currency': 'USD',
                'total_balance': '1',
                'granted_balance': '0',
                'topped_up_balance': '12345677.99',
              },
            ]),
            200,
          ),
        ).collect();
        expect(s.status, SnapshotStatus.ok);
      },
    );

    test('M3: one currency twice is refused even if one entry is bad', () {
      expect(
        parseDeepSeekBalance(
          body([
            {
              'currency': 'USD',
              'total_balance': '1',
              'granted_balance': '0',
              'topped_up_balance': '1',
            },
            {'currency': 'USD'},
          ]),
        ),
        isNull,
      );
    });

    test('M4: a declined config file says so, not "no key"', () async {
      codexToml('''
developer_instructions = """
Always respond in Korean.
"""

[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
''');
      final s = await withKey(
        'x',
        (_) async => http.Response(docExample, 200),
        env: const {},
      ).collect();
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, deepSeekDeclinedMessage);
      expect(await keys().hasHint(), DeepSeekHint.declined);
      // With the variable set the key comes from there.
      expect(await keys({'DEEPSEEK_API_KEY': marker}).readKey(), marker);
    });
  });

  test('Balance JSON round trip on a snapshot', () {
    final s = ProviderSnapshot(
      provider: ProviderId.deepseek,
      windows: const [],
      fetchedAt: now,
      status: SnapshotStatus.ok,
      balances: const [
        Balance(
          currency: BalanceCurrency.usd,
          total: '5.00',
          granted: '1',
          toppedUp: '4',
        ),
      ],
      balanceAvailable: false,
    );
    expect(ProviderSnapshot.fromJson(s.toJson()), s);
    expect(s.hasValues, isTrue);
  });
}

/// Runs [body], collecting what it prints into [printed].
Future<T> runZonedPrint<T>(Future<T> Function() body, List<String> printed) =>
    runZoned(
      body,
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => printed.add(line),
      ),
    );

/// Counts [readKey] calls; [onRead] runs during one.
class CountingKeys extends DeepSeekKeySource {
  CountingKeys(String home, {this.onRead})
    : super(
        homeDir: home,
        hasVariable: (_) => true,
        readVariable: (n) => n == 'DEEPSEEK_API_KEY' ? marker : null,
      );

  final void Function()? onRead;
  int reads = 0;

  @override
  Future<({String? key, bool declined})> lookupKey({
    bool Function()? proceed,
  }) async {
    reads++;
    onRead?.call();
    return super.lookupKey(proceed: proceed);
  }
}

/// Records which variables are read; [onStart] runs as the read begins.
class _ReportingKeys extends DeepSeekKeySource {
  _ReportingKeys(
    String home, {
    required this.onStart,
    required List<String> asked,
  }) : super(
         homeDir: home,
         hasVariable: (_) => true,
         readVariable: (n) {
           asked.add(n);
           return n == 'DEEPSEEK_API_KEY' ? marker : null;
         },
       );

  final void Function() onStart;

  @override
  Future<({String? key, bool declined})> lookupKey({bool Function()? proceed}) {
    onStart();
    return super.lookupKey(proceed: proceed);
  }
}

/// Gives [key] once [gate] completes.
class _GatedKeys extends DeepSeekKeySource {
  _GatedKeys(String home, this.key, this.gate) : super(homeDir: home);

  final String key;
  final Future<void> gate;

  @override
  Future<({String? key, bool declined})> lookupKey({
    bool Function()? proceed,
  }) async {
    await gate;
    return (key: key, declined: false);
  }
}
