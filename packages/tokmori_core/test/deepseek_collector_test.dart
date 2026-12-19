import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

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
  tearDown(() => home.deleteSync(recursive: true));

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

    test('unknown fields are ignored; only documented strings count', () {
      final r = parseDeepSeekBalance(
        jsonEncode({
          'is_available': false,
          'extra': {'a': 1},
          'balance_infos': [
            {
              'currency': 'USD',
              'total_balance': '5',
              'granted_balance': '0',
              'topped_up_balance': '5.5',
              'new_field': 'x',
            },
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
          ],
        }),
      )!;
      expect(r.available, isFalse);
      expect(r.balances.single.currency, BalanceCurrency.usd);
      expect(r.balances.single.total, '5');
      expect(r.balances.single.toppedUp, '5.5');
    });

    test('odd entries are skipped, odd shapes are unreadable', () {
      final r = parseDeepSeekBalance(
        jsonEncode({
          'is_available': true,
          'balance_infos': [
            {'currency': 'CNY', 'total_balance': 'abc'},
            {
              'currency': 'CNY',
              'total_balance': '1.00',
              'granted_balance': '0.00',
              'topped_up_balance': '1.00',
            },
            'nope',
          ],
        }),
      )!;
      expect(r.balances, hasLength(1));
      for (final bad in [
        'not json',
        '[]',
        '{}',
        '{"is_available": "yes", "balance_infos": []}',
        '{"is_available": true, "balance_infos": {}}',
        '{"is_available": true, "balance_infos": ["x"]}',
      ]) {
        final got = parseDeepSeekBalance(bad);
        expect(
          got == null || (got.available && got.balances.isEmpty),
          isTrue,
          reason: bad,
        );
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
              'currency': 'CNY',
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
      expect(await keys().hasHint(), isTrue);

      claudeSettings({
        'ANTHROPIC_BASE_URL': 'https://api.deepseek.com.evil.example/',
        'ANTHROPIC_AUTH_TOKEN': marker,
      });
      expect(await keys().readKey(), isNull);
      expect(await keys().hasHint(), isFalse);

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
      expect(await keys().hasHint(), isTrue);
    });

    test('Codex config: literal strings and escapes', () async {
      codexToml('''
[model_providers.deepseek]
base_url = 'https://api.deepseek.com'
experimental_bearer_token = 'sk-lit\\no-escape'
''');
      expect(await keys().readKey(), r'sk-lit\no-escape');
      codexToml('''
[model_providers.deepseek]
base_url = "https://api.deepseek.com/"
experimental_bearer_token = "sk-a\\"b"
''');
      expect(await keys().readKey(), 'sk-a"b');
    });

    test('Codex config: another host is never used', () async {
      codexToml('''
[model_providers.deepseek]
base_url = "https://proxy.example.com/v1"
experimental_bearer_token = "$marker"
''');
      expect(await keys().readKey(), isNull);
      // Not a DeepSeek setup that could be used: no offer either.
      expect(await keys().hasHint(), isFalse);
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
      expect(await keys({'DEEPSEEK_API_KEY': marker}).hasHint(), isTrue);
      expect(await keys({'ANTHROPIC_AUTH_TOKEN': marker}).readKey(), isNull);
      expect(
        await keys({
          'ANTHROPIC_BASE_URL': 'https://api.deepseek.com/anthropic',
          'ANTHROPIC_AUTH_TOKEN': marker,
        }).readKey(),
        marker,
      );
      expect(await keys().hasHint(), isFalse);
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
      expect(await keys().hasHint(), isFalse);
    });

    test('broken files never throw', () async {
      Directory(p.join(home.path, '.claude')).createSync();
      File(p.join(home.path, '.claude', 'settings.json'))
          .writeAsStringSync('{not json');
      codexToml('[model_providers.deepseek\nexperimental_bearer_token = "x');
      expect(await keys().readKey(), isNull);
      expect(await keys().hasHint(), isFalse);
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
    var allowed = true;

    setUp(() {
      sent = [];
      allowed = true;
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
      allowed: () => allowed,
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
      allowed = false;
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
      allowed = false;
      final counting = CountingKeys(home.path);
      final s = await DeepSeekCollector(
        client: MockClient((r) async => http.Response(docExample, 200)),
        keys: counting,
        allowed: () => allowed,
      ).collect();
      expect(counting.reads, 0);
      expect(s.status, SnapshotStatus.needsLogin);
    });

    test('turned off while the key was read: nothing is sent', () async {
      final counting = CountingKeys(home.path, onRead: () => allowed = false);
      final s = await DeepSeekCollector(
        client: MockClient((r) async {
          sent.add(r);
          return http.Response(docExample, 200);
        }),
        keys: counting,
        allowed: () => allowed,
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
  Future<String?> readKey() async {
    reads++;
    onRead?.call();
    return super.readKey();
  }
}
