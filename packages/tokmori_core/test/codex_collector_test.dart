import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/helpers.dart';
import 'support/temp_tree.dart';

const secret = 'eyJ-CODEX-SECRET-ACCESS-TOKEN';

String rpcStdout() => [
  '{"jsonrpc":"2.0","method":"codex/event","params":{"x":1}}',
  '{"id":1,"result":{"userAgent":"codex"}}',
  fixture('codex_rpc_rate_limits.json').trim(),
].join('\n');

void main() {
  final now = DateTime.utc(2026, 12, 18, 12);
  late Directory home;
  expectNoForbiddenCalls();

  void writeAuth({String? accountId = 'acct-FAKE'}) {
    final dir = Directory(p.join(home.path, '.codex'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'auth.json')).writeAsStringSync(
      jsonEncode({
        'tokens': {'access_token': secret, 'account_id': ?accountId},
      }),
    );
  }

  setUp(() => home = Directory.systemTemp.createTempSync('tokmori_codex_'));
  tearDown(() => deleteTempTree(home));

  CodexCollector collector(
    http.Client client,
    ProcessRunner run, {
    Duration httpTimeout = const Duration(seconds: 15),
  }) => CodexCollector(
    client: client,
    run: run,
    homeDir: home.path,
    clock: () => now,
    httpTimeout: httpTimeout,
  );

  final previous = ProviderSnapshot(
    provider: ProviderId.codex,
    plan: 'plus',
    windows: [UsageWindow(id: '5h', label: '5시간', usedPercent: 33)],
    fetchedAt: DateTime.utc(2026, 12, 18, 11),
    status: SnapshotStatus.ok,
  );

  group('parsers', () {
    test('parseCodexRpc finds the id:2 line', () {
      final s = parseCodexRpc(rpcStdout(), now)!;
      expect(s.provider, ProviderId.codex);
      expect(s.plan, 'plus');
      expect(s.status, SnapshotStatus.ok);
      expect(s.fetchedAt, now);
      expect(s.windows.map((w) => (w.id, w.label, w.usedPercent)), [
        ('5h', '5시간', 1.0),
        ('7d', '주간', 12.0),
      ]);
      expect(
        s.windows[0].resetAt,
        DateTime.fromMillisecondsSinceEpoch(1797607917000, isUtc: true),
      );
      expect(s.windows[0].duration, const Duration(hours: 5));
      expect(s.windows[1].duration, const Duration(days: 7));
      expect(
        s.windows[1].resetAt,
        DateTime.fromMillisecondsSinceEpoch(1798150677000, isUtc: true),
      );
    });

    test('parseCodexRpc: garbage / error / no windows -> null', () {
      expect(parseCodexRpc('garbage\n{not json', now), isNull);
      expect(parseCodexRpc('{"id":2,"error":{"code":-1}}', now), isNull);
      expect(
        parseCodexRpc('{"id":2,"result":{"rateLimits":{"primary":null}}}', now),
        isNull,
      );
    });

    test('parseCodexRpc: secondary null -> one window', () {
      final json = jsonDecode(
        fixture('codex_rpc_rate_limits.json'),
      ) as Map<String, dynamic>;
      (json['result']['rateLimits'] as Map)['secondary'] = null;
      final s = parseCodexRpc(jsonEncode(json), now)!;
      expect(s.windows.map((w) => w.id), ['5h']);
    });

    test('other window lengths -> hours id', () {
      final json = jsonDecode(
        fixture('codex_rpc_rate_limits.json'),
      ) as Map<String, dynamic>;
      (json['result']['rateLimits'] as Map)['primary'] = {
        'usedPercent': 7,
        'windowDurationMins': 60 * 24,
      };
      final s = parseCodexRpc(jsonEncode(json), now)!;
      expect(s.windows.first.id, '24h');
      expect(s.windows.first.label, '24시간');
      expect(s.windows.first.resetAt, isNull);
    });

    test('review #12: an unrepresentable reset time only drops resetAt', () {
      final json = jsonDecode(
        fixture('codex_rpc_rate_limits.json'),
      ) as Map<String, dynamic>;
      ((json['result'] as Map)['rateLimits'] as Map)['primary']['resetsAt'] =
          10000000000000;
      final s = parseCodexRpc(jsonEncode(json), now)!;
      expect(s.windows.map((w) => (w.id, w.resetAt == null)), [
        ('5h', true),
        ('7d', false),
      ]);
      expect(
        parseCodexWham({
          'rate_limit': {
            'primary_window': {
              'used_percent': 3,
              'limit_window_seconds': 18000,
              'reset_at': -1e20,
            },
          },
        }).map((w) => (w.id, w.resetAt)),
        [('5h', null)],
      );
    });

    test('review #9: out-of-range used percents are skipped', () {
      expect(
        parseCodexWham({
          'rate_limit': {
            'primary_window': {
              'used_percent': 120,
              'limit_window_seconds': 18000,
            },
            'secondary_window': {
              'used_percent': -3,
              'limit_window_seconds': 604800,
            },
          },
        }),
        isEmpty,
      );
      expect(
        parseCodexRpc(
          '{"id":2,"result":{"rateLimits":{"primary":'
          '{"usedPercent":101,"windowDurationMins":300}}}}',
          now,
        ),
        isNull,
      );
    });

    test(
      'review #7: a notification with a nested id 2 is not the response',
      () {
        final stdout = [
          '{"method":"codex/event","params":{"id":2}}',
          fixture('codex_rpc_rate_limits.json').trim(),
        ].join('\n');
        expect(parseCodexRpc(stdout, now)!.windows.length, 2);
      },
    );

    test('parseCodexWham fixture', () {
      final json =
          jsonDecode(fixture('codex_wham_usage.json')) as Map<String, dynamic>;
      final ws = parseCodexWham(json);
      expect(ws.map((w) => (w.id, w.usedPercent)), [('5h', 1.0), ('7d', 12.0)]);
      expect(
        ws[0].resetAt,
        DateTime.fromMillisecondsSinceEpoch(1797607918000, isUtc: true),
      );
      expect(ws[0].duration, const Duration(hours: 5));
      expect(ws[1].duration, const Duration(days: 7));
      expect(codexPlanFromWham(json), 'plus');
    });

    test('parseCodexWham unexpected shapes -> skipped', () {
      expect(parseCodexWham({}), isEmpty);
      expect(parseCodexWham({'rate_limit': 'x'}), isEmpty);
      expect(
        parseCodexWham({
          'rate_limit': {
            'primary_window': {'used_percent': null},
            'secondary_window': {
              'used_percent': 4,
              'limit_window_seconds': 604800,
              'reset_at': 'soon',
            },
          },
        }).map((w) => (w.id, w.resetAt)),
        [('7d', null)],
      );
      expect(codexPlanFromWham({}), isNull);
    });
  });

  group('CodexCollector', () {
    test('RPC ok -> http never called, exact stdin and stopWhen', () async {
      final calls = <RunCall>[];
      bool Function(String line)? seen;
      Future<ProcessOutput> run(
        String executable,
        List<String> args, {
        Duration timeout = const Duration(seconds: 30),
        Map<String, String>? environment,
        String? stdin,
        String? workingDirectory,
        bool Function(String line)? stopWhen,
        bool Function(String name)? keepVariable,
      }) async {
        calls.add(
          RunCall(
            executable,
            args,
            stdin,
            environment,
            workingDirectory,
            timeout,
          ),
        );
        seen = stopWhen;
        return out(rpcStdout());
      }

      final s = await collector(noHttp(), run).collect();
      final stopWhen = seen;
      expect(s.status, SnapshotStatus.ok);
      expect(s.plan, 'plus');
      expect(s.windows.length, 2);
      expect(calls.single.executable, 'codex');
      expect(calls.single.args, ['app-server']);
      expect(calls.single.timeout, const Duration(seconds: 20));
      expect(
        calls.single.stdin,
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":'
        '{"name":"tokmori","title":"Tokmori","version":"0.1.0"}}}\n'
        '{"jsonrpc":"2.0","method":"initialized"}\n'
        '{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}\n',
      );
      expect(stopWhen, isNotNull);
      expect(stopWhen!(fixture('codex_rpc_rate_limits.json').trim()), isTrue);
      expect(stopWhen('{"id":1,"result":{}}'), isFalse);
      expect(stopWhen('{"id":22,"result":{}}'), isFalse);
      // review #7: only a top-level response with result or error counts.
      expect(stopWhen('{"method":"codex/event","params":{"id":2}}'), isFalse);
      expect(stopWhen('{"id":2}'), isFalse);
      expect(stopWhen('{"id":2,"error":{"code":-1}}'), isTrue);
      expect(stopWhen('{"id":2,"res'), isFalse);
      expect(stopWhen('not json "id":2'), isFalse);
    });

    test('review #7: notification and response in separate chunks', () async {
      // Feeds stdout line by line to stopWhen and stops at the first match,
      // like the real runner does.
      final lines = [
        '{"jsonrpc":"2.0","method":"codex/event","params":{"id":2}}',
        '{"id":1,"result":{"userAgent":"codex"}}',
        fixture('codex_rpc_rate_limits.json').trim(),
      ];
      Future<ProcessOutput> run(
        String executable,
        List<String> args, {
        Duration timeout = const Duration(seconds: 30),
        Map<String, String>? environment,
        String? stdin,
        String? workingDirectory,
        bool Function(String line)? stopWhen,
        bool Function(String name)? keepVariable,
      }) async {
        final seen = <String>[];
        for (final l in lines) {
          seen.add(l);
          if (stopWhen != null && stopWhen(l)) break;
        }
        return out(seen.join('\n'));
      }

      final s = await collector(noHttp(), run).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.windows.length, 2);
    });

    test('RPC exit code 1 -> wham used -> ok', () async {
      writeAuth();
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response(fixture('codex_wham_usage.json'), 200);
      });
      final run = fakeRunner([], (c) async => out('error: boom', exitCode: 1));
      final s = await collector(client, run).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.plan, 'plus');
      expect(s.windows.map((w) => w.id), ['5h', '7d']);
      final req = requests.single;
      expect(req.url.toString(), 'https://chatgpt.com/backend-api/wham/usage');
      expect(req.headers['Authorization'], 'Bearer $secret');
      expect(req.headers['ChatGPT-Account-Id'], 'acct-FAKE');
      expect(req.headers['User-Agent'], 'codex-cli');
      final text = jsonEncode(s.toJson());
      expect(text, isNot(contains(secret)));
      expect(text, isNot(contains('example.com')));
      expect(text, isNot(contains('acct-FAKE')));
      expect(text, isNot(contains('user-FAKE')));
    });

    test('wham without account id omits the header', () async {
      writeAuth(accountId: null);
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response(fixture('codex_wham_usage.json'), 200);
      });
      final run = fakeRunner(
        [],
        (c) async => throw ExecutableNotFound('codex'),
      );
      final s = await collector(client, run).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(
        requests.single.headers.containsKey('ChatGPT-Account-Id'),
        isFalse,
      );
    });

    test('RPC timed out -> wham fallback (Review Focus 3)', () async {
      writeAuth();
      final client = MockClient(
        (_) async => http.Response(fixture('codex_wham_usage.json'), 200),
      );
      final run = fakeRunner(
        [],
        (c) async => out('', exitCode: -1, timedOut: true),
      );
      expect(
        (await collector(client, run).collect()).status,
        SnapshotStatus.ok,
      );
    });

    test(
      'codex missing and no auth file -> notInstalled (Review Focus 2)',
      () async {
        final run = fakeRunner(
          [],
          (c) async => throw ExecutableNotFound('codex'),
        );
        final s = await collector(noHttp(), run).collect();
        expect(s.status, SnapshotStatus.notInstalled);
        expect(s.message, 'Codex CLI를 설치하고 로그인해 주세요');
      },
    );

    test('wham 401 -> needsLogin', () async {
      writeAuth();
      final client = MockClient(
        (_) async => http.Response('{"detail":"$secret"}', 401),
      );
      final run = fakeRunner([], (c) async => out('', exitCode: 1));
      final s = await collector(client, run).collect(previous: previous);
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, 'Codex를 한 번 실행해 주세요');
      expect(s.windows, previous.windows);
      expect(s.failure, FailureReason.auth);
      expect(jsonEncode(s.toJson()), isNot(contains(secret)));
    });

    test('wham 429 -> rateLimited with Retry-After (review A1)', () async {
      writeAuth();
      final client = MockClient(
        (_) async => http.Response('', 429, headers: {'retry-after': '40'}),
      );
      final run = fakeRunner([], (c) async => out('', exitCode: 1));
      final s = await collector(client, run).collect(previous: previous);
      expect(s.status, SnapshotStatus.stale);
      expect(s.failure, FailureReason.rateLimited);
      expect(s.retryAfter, const Duration(seconds: 40));
    });

    test('garbage stdout and wham 500 -> stale keeping previous', () async {
      writeAuth();
      final client = MockClient((_) async => http.Response('oops', 500));
      final run = fakeRunner([], (c) async => out('%%% garbage %%%'));
      final s = await collector(client, run).collect(previous: previous);
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, previous.windows);
      expect(s.fetchedAt, previous.fetchedAt);
      expect(s.plan, 'plus');
      expect(s.failure, FailureReason.serverError);
    });

    test('CLI present but failing, auth file unreadable -> stale', () async {
      Directory(p.join(home.path, '.codex')).createSync();
      File(p.join(home.path, '.codex', 'auth.json')).writeAsStringSync('nope');
      final run = fakeRunner([], (c) async => out('', exitCode: 1));
      final s = await collector(noHttp(), run).collect(previous: previous);
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, previous.windows);
    });

    test('wham 200 with zero windows -> error keeping previous', () async {
      writeAuth();
      final client = MockClient((_) async => http.Response('{}', 200));
      final run = fakeRunner([], (c) async => out('', exitCode: 1));
      final s = await collector(client, run).collect(previous: previous);
      expect(s.status, SnapshotStatus.error);
      expect(s.windows, previous.windows);
      expect(s.failure, FailureReason.badResponse);
    });

    test('review #1: wham redirects are not followed; 302 -> stale', () async {
      writeAuth();
      final requests = <http.BaseRequest>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response(
          '',
          302,
          headers: {'location': 'https://evil.example/usage'},
        );
      });
      final run = fakeRunner([], (c) async => out('', exitCode: 1));
      final s = await collector(client, run).collect(previous: previous);
      expect(requests.single.followRedirects, isFalse);
      expect(requests.single.headers['ChatGPT-Account-Id'], 'acct-FAKE');
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, previous.windows);
    });

    test(
      'review #11: a hanging wham request is aborted at the timeout',
      () async {
        writeAuth();
        final hang = HangingClient(sendHeaders: true);
        final run = fakeRunner([], (c) async => out('', exitCode: 1));
        final s = await collector(
          hang,
          run,
          httpTimeout: const Duration(milliseconds: 50),
        ).collect(previous: previous);
        expect(s.status, SnapshotStatus.stale);
        expect(s.windows, previous.windows);
        expect(hang.aborted, 1);
      },
    );

    test(
      'review #12: unreadable RPC output still falls back to wham',
      () async {
        writeAuth();
        final client = MockClient(
          (_) async => http.Response(fixture('codex_wham_usage.json'), 200),
        );
        final run = fakeRunner(
          [],
          (c) async => out(
            '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":1,'
            '"windowDurationMins":1e400}}}}',
          ),
        );
        final s = await collector(client, run).collect();
        expect(s.status, SnapshotStatus.ok);
        expect(s.windows.map((w) => w.id), ['5h', '7d']);
      },
    );

    test('network error -> stale, never throws', () async {
      writeAuth();
      final client = MockClient(
        (_) async => throw const SocketException('down'),
      );
      final run = fakeRunner([], (c) async => throw StateError('x'));
      final s = await collector(client, run).collect();
      expect(s.status, SnapshotStatus.stale);
    });
  });
}
