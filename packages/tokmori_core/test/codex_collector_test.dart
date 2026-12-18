import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/helpers.dart';

const secret = 'eyJ-CODEX-SECRET-ACCESS-TOKEN';

String rpcStdout() => [
  '{"jsonrpc":"2.0","method":"codex/event","params":{"x":1}}',
  '{"id":1,"result":{"userAgent":"codex"}}',
  fixture('codex_rpc_rate_limits.json').trim(),
].join('\n');

void main() {
  final now = DateTime.utc(2026, 12, 18, 12);
  late Directory home;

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
  tearDown(() => home.deleteSync(recursive: true));

  CodexCollector collector(http.Client client, ProcessRunner run) =>
      CodexCollector(
        client: client,
        run: run,
        homeDir: home.path,
        clock: () => now,
      );

  final noHttp = MockClient((_) async => fail('http must not be called'));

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

      final s = await collector(noHttp, run).collect();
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
      expect(jsonEncode(s.toJson()), isNot(contains(secret)));
      expect(jsonEncode(s.toJson()), isNot(contains('example.com')));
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
        final s = await collector(noHttp, run).collect();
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
      expect(jsonEncode(s.toJson()), isNot(contains(secret)));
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
    });

    test('CLI present but failing, auth file unreadable -> stale', () async {
      Directory(p.join(home.path, '.codex')).createSync();
      File(p.join(home.path, '.codex', 'auth.json')).writeAsStringSync('nope');
      final run = fakeRunner([], (c) async => out('', exitCode: 1));
      final s = await collector(noHttp, run).collect(previous: previous);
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
    });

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
