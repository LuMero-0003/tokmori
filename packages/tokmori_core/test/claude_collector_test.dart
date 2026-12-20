import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/helpers.dart';
import 'support/temp_tree.dart';

const token1 = 'sk-ant-oat01-FIRST-SECRET-TOKEN';
const token2 = 'sk-ant-oat01-SECOND-SECRET-TOKEN';

void main() {
  final now = DateTime.utc(2026, 12, 18, 12);
  late Directory home;
  expectNoForbiddenCalls();

  void writeCreds(String token, {String plan = 'pro'}) {
    final dir = Directory(p.join(home.path, '.claude'))
      ..createSync(recursive: true);
    File(p.join(dir.path, '.credentials.json')).writeAsStringSync(
      jsonEncode({
        'claudeAiOauth': {'accessToken': token, 'subscriptionType': plan},
      }),
    );
  }

  setUp(() => home = Directory.systemTemp.createTempSync('tokmori_claude_'));
  tearDown(() => deleteTempTree(home));

  ClaudeCollector collector(
    http.Client client,
    ProcessRunner run, {
    Duration httpTimeout = const Duration(seconds: 15),
  }) => ClaudeCollector(
    client: client,
    run: run,
    homeDir: home.path,
    clock: () => now,
    httpTimeout: httpTimeout,
  );

  final previous = ProviderSnapshot(
    provider: ProviderId.claude,
    plan: 'pro',
    windows: [UsageWindow(id: '5h', label: '5시간', usedPercent: 40)],
    fetchedAt: DateTime.utc(2026, 12, 18, 11),
    status: SnapshotStatus.ok,
  );

  /// 401 for token1, [retry] for token2; the CLI writes token2.
  Future<ProviderSnapshot> refreshFlow(
    http.Client Function() retryClient, {
    ProcessOutput? cli,
    Duration httpTimeout = const Duration(seconds: 15),
    ProviderSnapshot? prev,
  }) async {
    writeCreds(token1);
    final calls = <RunCall>[];
    final run = fakeRunner(calls, (c) async {
      writeCreds(token2);
      return cli ?? out(fixture('claude_cli_usage.json'));
    });
    final retry = retryClient();
    final client = _SwitchClient(
      (req) => req.headers['Authorization'] == 'Bearer $token1'
          ? MockClient((_) async => http.Response('', 401))
          : retry,
    );
    final s = await collector(
      client,
      run,
      httpTimeout: httpTimeout,
    ).collect(previous: prev);
    expect(calls.length, 1);
    expect(client.tokens, ['Bearer $token1', 'Bearer $token2']);
    final text = jsonEncode(s.toJson());
    expect(text, isNot(contains(token1)));
    expect(text, isNot(contains(token2)));
    return s;
  }

  void expectNoToken(ProviderSnapshot s) {
    final text = jsonEncode(s.toJson());
    expect(text, isNot(contains(token1)));
    expect(text, isNot(contains(token2)));
  }

  group('parseClaudeUsage', () {
    test('fixture -> 5h, 7d, 7d:fable', () {
      final ws = parseClaudeUsage(
        jsonDecode(fixture('claude_usage.json')) as Map<String, dynamic>,
      );
      expect(ws.map((w) => w.id), ['5h', '7d', '7d:fable']);
      expect(ws[0].usedPercent, 2.0);
      expect(ws[0].duration, const Duration(hours: 5));
      expect(ws[0].resetAt, DateTime.utc(2026, 12, 18, 18, 20));
      expect(ws[0].label, '5시간');
      expect(ws[1].usedPercent, 27.0);
      expect(ws[1].duration, const Duration(days: 7));
      expect(ws[1].resetAt, DateTime.utc(2026, 12, 22, 13));
      expect(ws[1].label, '주간');
      expect(ws[2].usedPercent, 5.0);
      expect(ws[2].label, '주간 · Fable');
      expect(ws[2].duration, const Duration(days: 7));
      expect(ws[2].resetAt, DateTime.utc(2026, 12, 22, 13));
    });

    test('null five_hour / seven_day are omitted', () {
      final json =
          jsonDecode(fixture('claude_usage.json')) as Map<String, dynamic>;
      json['five_hour'] = null;
      expect(parseClaudeUsage(json).map((w) => w.id), ['7d', '7d:fable']);
      json['seven_day'] = null;
      expect(parseClaudeUsage(json).map((w) => w.id), ['7d:fable']);
    });

    test('unexpected shapes are skipped (Review Focus 4)', () {
      expect(parseClaudeUsage({}), isEmpty);
      expect(
        parseClaudeUsage({
          'five_hour': {'utilization': 'x', 'resets_at': 3},
          'seven_day': {'utilization': 10, 'resets_at': 'not a date'},
          'limits': [
            null,
            'x',
            {'kind': 'weekly_scoped'},
            {'kind': 'weekly_scoped', 'percent': 3, 'scope': 5},
            {'kind': 'other', 'percent': 3},
          ],
          'extra': {'whatever': true},
        }).map((w) => (w.id, w.usedPercent, w.resetAt)),
        [('7d', 10.0, null)],
      );
      expect(parseClaudeUsage({'limits': 'nope', 'five_hour': []}), isEmpty);
    });
  });

  test('review #9: out-of-range percents are skipped, not clamped', () {
    expect(
      parseClaudeUsage({
        'five_hour': {'utilization': -1, 'resets_at': '2026-12-18T18:20:00Z'},
        'seven_day': {'utilization': 150},
        'limits': [
          {'kind': 'weekly_scoped', 'percent': 101, 'scope_key': 'fable'},
          {'kind': 'weekly_scoped', 'percent': 100, 'scope_key': 'max'},
        ],
      }).map((w) => (w.id, w.usedPercent)),
      [('7d:max', 100.0)],
    );
    expect(
      parseClaudeCliUsage(
        'Current session: 250% used\nCurrent week (all models): 0% used',
      ).map((w) => (w.id, w.usedPercent)),
      [('7d', 0.0)],
    );
  });

  group('parseClaudeCliUsage', () {
    test('fixture result text', () {
      final result =
          (jsonDecode(fixture('claude_cli_usage.json'))
                  as Map<String, dynamic>)['result']
              as String;
      final ws = parseClaudeCliUsage(result);
      expect(ws.map((w) => (w.id, w.usedPercent, w.label)), [
        ('5h', 2.0, '5시간'),
        ('7d', 27.0, '주간'),
        ('7d:fable', 5.0, '주간 · Fable'),
      ]);
      expect(ws.every((w) => w.resetAt == null), isTrue);
    });

    test('unrelated text -> empty', () {
      expect(parseClaudeCliUsage('hello'), isEmpty);
    });
  });

  group('ClaudeCollector', () {
    test('200 -> ok, plan from credentials, runner never called', () async {
      writeCreds(token1);
      final requests = <http.Request>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response(fixture('claude_usage.json'), 200);
      });
      final s = await collector(client, neverRun).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.provider, ProviderId.claude);
      expect(s.plan, 'pro');
      expect(s.windows.length, 3);
      expect(s.fetchedAt, now);
      expect(s.message, isNull);
      expect(
        requests.first.url.toString(),
        'https://api.anthropic.com/api/oauth/usage',
      );
      expect(requests.first.headers['Authorization'], 'Bearer $token1');
      expect(requests.first.headers['anthropic-beta'], 'oauth-2025-04-20');
      // The profile answered with something else: the credentials' plan.
      expect(requests.map((r) => r.method), everyElement('GET'));
      expectNoToken(s);
    });

    test('the plan comes from the profile, read at most hourly', () async {
      writeCreds(token1);
      var clock = now;
      final urls = <String>[];
      final client = MockClient((req) async {
        urls.add(req.url.path);
        expect(req.method, 'GET');
        expect(req.headers['Authorization'], 'Bearer $token1');
        if (req.url.path == '/api/oauth/profile') {
          return http.Response(
            jsonEncode({
              'account': {'has_claude_max': true, 'has_claude_pro': false},
              'organization': {
                'organization_type': 'claude_max',
                'rate_limit_tier': 'default_claude_max_5x',
              },
            }),
            200,
          );
        }
        return http.Response(fixture('claude_usage.json'), 200);
      });
      final c = ClaudeCollector(
        client: client,
        run: neverRun,
        homeDir: home.path,
        clock: () => clock,
      );
      final s = await c.collect();
      expect(s.plan, 'max_5x');
      expect(planDisplayName(s.plan), 'Max 5x');
      expect(urls, ['/api/oauth/usage', '/api/oauth/profile']);
      expectNoToken(s);

      clock = now.add(const Duration(minutes: 30));
      expect((await c.collect()).plan, 'max_5x');
      expect(urls.length, 3, reason: 'profile reused within the hour');

      clock = now.add(const Duration(hours: 2));
      await c.collect();
      expect(urls.last, '/api/oauth/profile');
    });

    test('a failed profile read keeps the credentials plan', () async {
      writeCreds(token1);
      final client = MockClient((req) async {
        if (req.url.path == '/api/oauth/profile') {
          return http.Response('', 500);
        }
        return http.Response(fixture('claude_usage.json'), 200);
      });
      final s = await collector(client, neverRun).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.plan, 'pro');
    });

    test('another account: the old profile plan is dropped', () async {
      writeCreds(token1);
      var profileFails = false;
      final client = MockClient((req) async {
        if (req.url.path == '/api/oauth/profile') {
          if (profileFails) return http.Response('', 500);
          return http.Response(
            jsonEncode({
              'organization': {
                'organization_type': 'claude_max',
                'rate_limit_tier': 'default_claude_max_20x',
              },
            }),
            200,
          );
        }
        return http.Response(fixture('claude_usage.json'), 200);
      });
      final c = collector(client, neverRun);
      expect((await c.collect()).plan, 'max_20x');
      // Signed in to a Pro account ten minutes later; its profile fails.
      writeCreds(token2, plan: 'pro');
      profileFails = true;
      final s = await c.collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.plan, 'pro');
      expectNoToken(s);
    });

    test('a failing profile is asked at most hourly', () async {
      writeCreds(token1);
      var clock = now;
      var profileCalls = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/oauth/profile') {
          profileCalls++;
          return http.Response('', 403);
        }
        return http.Response(fixture('claude_usage.json'), 200);
      });
      final c = ClaudeCollector(
        client: client,
        run: neverRun,
        homeDir: home.path,
        clock: () => clock,
      );
      for (var i = 0; i < 5; i++) {
        clock = now.add(Duration(minutes: i));
        expect((await c.collect()).status, SnapshotStatus.ok);
      }
      expect(profileCalls, 1);
      clock = now.add(const Duration(hours: 1, minutes: 1));
      await c.collect();
      expect(profileCalls, 2);
    });

    test('a profile body that is not UTF-8 keeps the usage', () async {
      writeCreds(token1);
      final client = MockClient((req) async {
        if (req.url.path == '/api/oauth/profile') {
          return http.Response.bytes(
            [0x7b, 0xff, 0xfe, 0x7d],
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response(fixture('claude_usage.json'), 200);
      });
      final s = await collector(client, neverRun).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.windows, isNotEmpty);
      expect(s.plan, 'pro');
    });

    test('401 -> CLI -> re-read token -> 200', () async {
      writeCreds(token1);
      final calls = <RunCall>[];
      final run = fakeRunner(calls, (c) async {
        writeCreds(token2);
        return out(fixture('claude_cli_usage.json'));
      });
      final tokens = <String?>[];
      final client = MockClient((req) async {
        tokens.add(req.headers['Authorization']);
        return req.headers['Authorization'] == 'Bearer $token2'
            ? http.Response(fixture('claude_usage.json'), 200)
            : http.Response('{"error":"$token1"}', 401);
      });
      final s = await collector(client, run).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.windows.first.resetAt, isNotNull);
      expect(calls.length, 1);
      expect(calls.single.executable, 'claude');
      expect(calls.single.args, ['-p', '/usage', '--output-format', 'json']);
      expect(calls.single.workingDirectory, Directory.systemTemp.path);
      expect(calls.single.timeout, const Duration(seconds: 60));
      // Usage, usage again with the refreshed token, then the profile.
      expect(tokens, ['Bearer $token1', 'Bearer $token2', 'Bearer $token2']);
      expectNoToken(s);
    });

    test('401, CLI ok, retry 401 -> windows from CLI text', () async {
      writeCreds(token1);
      final calls = <RunCall>[];
      final run = fakeRunner(
        calls,
        (c) async => out(fixture('claude_cli_usage.json')),
      );
      final client = MockClient((req) async => http.Response('', 401));
      final s = await collector(client, run).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.plan, 'pro');
      expect(s.windows.map((w) => (w.id, w.usedPercent)), [
        ('5h', 2.0),
        ('7d', 27.0),
        ('7d:fable', 5.0),
      ]);
      expect(calls.length, 1);
      expectNoToken(s);
    });

    test('missing credentials -> needsLogin (Review Focus 1)', () async {
      final s = await collector(noHttp(), neverRun).collect();
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, 'Claude Code에 로그인해 주세요');
      expect(s.windows, isEmpty);
    });

    test('credentials not JSON / missing token -> needsLogin', () async {
      final dir = Directory(p.join(home.path, '.claude'))..createSync();
      final f = File(p.join(dir.path, '.credentials.json'))
        ..writeAsStringSync('{{{');
      final c = collector(noHttp(), neverRun);
      expect((await c.collect()).status, SnapshotStatus.needsLogin);
      f.writeAsStringSync('{"claudeAiOauth":{"accessToken":null}}');
      expect((await c.collect()).status, SnapshotStatus.needsLogin);
      f.writeAsStringSync('[1,2]');
      expect((await c.collect()).status, SnapshotStatus.needsLogin);
    });

    test('500 with previous -> stale keeping previous', () async {
      writeCreds(token1);
      final previous = ProviderSnapshot(
        provider: ProviderId.claude,
        plan: 'pro',
        windows: [UsageWindow(id: '5h', label: '5시간', usedPercent: 40)],
        fetchedAt: DateTime.utc(2026, 12, 18, 11),
        status: SnapshotStatus.ok,
      );
      final client = MockClient(
        (_) async => http.Response('boom $token1', 500),
      );
      final s = await collector(client, neverRun).collect(previous: previous);
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, previous.windows);
      expect(s.fetchedAt, previous.fetchedAt);
      expect(s.plan, 'pro');
      expect(s.message, 'Claude 사용량을 가져오지 못했어요');
      expectNoToken(s);
    });

    test('200 with non-JSON body -> stale, no throw', () async {
      writeCreds(token1);
      final client = MockClient((_) async => http.Response('not json', 200));
      final s = await collector(client, neverRun).collect();
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, isEmpty);
    });

    test('200 with zero readable windows -> error, keeps previous', () async {
      writeCreds(token1);
      final previous = ProviderSnapshot(
        provider: ProviderId.claude,
        windows: [UsageWindow(id: '5h', label: '5시간', usedPercent: 40)],
        fetchedAt: DateTime.utc(2026, 12, 18, 11),
        status: SnapshotStatus.ok,
      );
      final client = MockClient(
        (_) async => http.Response('{"five_hour":null}', 200),
      );
      final s = await collector(client, neverRun).collect(previous: previous);
      expect(s.status, SnapshotStatus.error);
      expect(s.windows, previous.windows);
      expect(s.fetchedAt, previous.fetchedAt);
    });

    test(
      'review #9: 200 with only invalid percents -> error, keeps previous',
      () async {
        writeCreds(token1);
        final client = MockClient(
          (_) async => http.Response('{"five_hour":{"utilization":-1}}', 200),
        );
        final s = await collector(client, neverRun).collect(previous: previous);
        expect(s.status, SnapshotStatus.error);
        expect(s.windows, previous.windows);
      },
    );

    test('network exception -> stale', () async {
      writeCreds(token1);
      final client = MockClient((_) async => throw http.ClientException('x'));
      final s = await collector(client, neverRun).collect();
      expect(s.status, SnapshotStatus.stale);
    });

    test('CLI timed out -> stale (Review Focus 3)', () async {
      writeCreds(token1);
      final previous = ProviderSnapshot(
        provider: ProviderId.claude,
        windows: [UsageWindow(id: '5h', label: '5시간', usedPercent: 40)],
        fetchedAt: DateTime.utc(2026, 12, 18, 11),
        status: SnapshotStatus.ok,
      );
      final calls = <RunCall>[];
      final run = fakeRunner(
        calls,
        (c) async => out('', exitCode: -1, timedOut: true),
      );
      final client = MockClient((_) async => http.Response('', 401));
      final s = await collector(client, run).collect(previous: previous);
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, previous.windows);
      expect(calls.length, 1);
    });

    test('CLI timed out, no previous -> stale', () async {
      writeCreds(token1);
      final run = fakeRunner(
        [],
        (c) async => out('', exitCode: -1, timedOut: true),
      );
      final client = MockClient((_) async => http.Response('', 401));
      final s = await collector(client, run).collect();
      expect(s.status, SnapshotStatus.stale);
    });

    test('claude not found + 401 -> needsLogin without previous', () async {
      writeCreds(token1);
      final run = fakeRunner(
        [],
        (c) async => throw ExecutableNotFound('claude'),
      );
      final client = MockClient((_) async => http.Response('', 401));
      final s = await collector(client, run).collect();
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, 'Claude Code를 한 번 실행해 주세요');
    });

    test('claude not found + 401 -> stale with previous', () async {
      writeCreds(token1);
      final previous = ProviderSnapshot(
        provider: ProviderId.claude,
        windows: [UsageWindow(id: '5h', label: '5시간', usedPercent: 40)],
        fetchedAt: DateTime.utc(2026, 12, 18, 11),
        status: SnapshotStatus.ok,
      );
      final run = fakeRunner(
        [],
        (c) async => throw ExecutableNotFound('claude'),
      );
      final client = MockClient((_) async => http.Response('', 401));
      final s = await collector(client, run).collect(previous: previous);
      expect(s.status, SnapshotStatus.stale);
      expect(s.message, 'Claude Code를 한 번 실행해 주세요');
      expect(s.windows, previous.windows);
    });

    group('review #5: 401, CLI ok, retry fails -> windows from CLI', () {
      void expectCliWindows(ProviderSnapshot s) {
        expect(s.status, SnapshotStatus.ok);
        expect(s.plan, 'pro');
        expect(s.windows.map((w) => (w.id, w.usedPercent, w.resetAt)), [
          ('5h', 2.0, null),
          ('7d', 27.0, null),
          ('7d:fable', 5.0, null),
        ]);
      }

      test('retry 500', () async {
        expectCliWindows(
          await refreshFlow(
            () => MockClient((_) async => http.Response('', 500)),
          ),
        );
      });

      test('retry times out', () async {
        final hang = HangingClient();
        expectCliWindows(
          await refreshFlow(
            () => hang,
            httpTimeout: const Duration(milliseconds: 50),
          ),
        );
        expect(hang.aborted, 1);
      });

      test('retry 200 with invalid JSON', () async {
        expectCliWindows(
          await refreshFlow(
            () => MockClient((_) async => http.Response('not json', 200)),
          ),
        );
      });

      test('retry 200 without readable windows', () async {
        expectCliWindows(
          await refreshFlow(
            () => MockClient(
              (_) async => http.Response('{"five_hour":null}', 200),
            ),
          ),
        );
      });

      test(
        'retry 500 and unusable CLI output -> stale keeping previous',
        () async {
          final s = await refreshFlow(
            () => MockClient((_) async => http.Response('', 500)),
            cli: out('{"result":"nothing here"}'),
            prev: previous,
          );
          expect(s.status, SnapshotStatus.stale);
          expect(s.windows, previous.windows);
          expect(s.message, 'Claude 사용량을 가져오지 못했어요');
        },
      );
    });

    group('review #6: failed CLI output is never used as usage', () {
      for (final (name, cli) in [
        (
          'exit 1 with is_error',
          out(
            '{"is_error":true,"result":"Current session: 0% used"}',
            exitCode: 1,
          ),
        ),
        (
          'exit 0 with is_error',
          out('{"is_error":true,"result":"Current session: 0% used"}'),
        ),
        (
          'exit 1 with readable text',
          out(fixture('claude_cli_usage.json'), exitCode: 1),
        ),
      ]) {
        test(name, () async {
          final s = await refreshFlow(
            () => MockClient((_) async => http.Response('', 401)),
            cli: cli,
            prev: previous,
          );
          expect(s.status, SnapshotStatus.stale);
          expect(s.windows, previous.windows);
          expect(s.message, 'Claude Code를 한 번 실행해 주세요');
        });
      }
    });

    test('review #1: redirects are not followed; 302 -> stale', () async {
      writeCreds(token1);
      final requests = <http.BaseRequest>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response(
          '',
          302,
          headers: {'location': 'https://evil.example/usage'},
        );
      });
      final s = await collector(client, neverRun).collect(previous: previous);
      expect(requests.single.followRedirects, isFalse);
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, previous.windows);
    });

    test('review #11: a hanging request is aborted at the timeout', () async {
      writeCreds(token1);
      final hang = HangingClient();
      final s = await collector(
        hang,
        neverRun,
        httpTimeout: const Duration(milliseconds: 50),
      ).collect(previous: previous);
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, previous.windows);
      expect(hang.requests.single, isA<http.Abortable>());
      expect(hang.aborted, 1);
    });

    test(
      'review #11: a body that never ends is aborted at the timeout',
      () async {
        writeCreds(token1);
        final hang = HangingClient(sendHeaders: true);
        final s = await collector(
          hang,
          neverRun,
          httpTimeout: const Duration(milliseconds: 50),
        ).collect(previous: previous);
        expect(s.status, SnapshotStatus.stale);
        expect(hang.aborted, 1);
      },
    );

    test('runner throwing anything else never escapes', () async {
      writeCreds(token1);
      final run = fakeRunner([], (c) async => throw StateError('boom'));
      final client = MockClient((_) async => http.Response('', 401));
      final s = await collector(client, run).collect();
      expect(s.status, isNot(SnapshotStatus.ok));
    });
  });

  group('failure reasons (review A1)', () {
    Future<ProviderSnapshot> answering(
      http.Response Function() r, {
      ProviderSnapshot? prev,
    }) {
      writeCreds(token1);
      return collector(
        MockClient((_) async => r()),
        neverRun,
      ).collect(previous: prev);
    }

    test('429 with Retry-After: rateLimited, values kept', () async {
      final s = await answering(
        () => http.Response('', 429, headers: {'retry-after': '30'}),
        prev: previous,
      );
      expect(s.status, SnapshotStatus.stale);
      expect(s.failure, FailureReason.rateLimited);
      expect(s.retryAfter, const Duration(seconds: 30));
      expect(s.windows, previous.windows);
      expect(s.fetchedAt, previous.fetchedAt);
    });

    test('429 with Retry-After 0: rateLimited without a delay', () async {
      final s = await answering(
        () => http.Response('', 429, headers: {'retry-after': '0'}),
      );
      expect(s.failure, FailureReason.rateLimited);
      expect(s.retryAfter, isNull);
    });

    test('5xx: serverError', () async {
      for (final code in [500, 502, 503]) {
        final s = await answering(() => http.Response('', code));
        expect(s.failure, FailureReason.serverError, reason: '$code');
      }
    });

    test('bad JSON or no readable window: badResponse', () async {
      expect(
        (await answering(() => http.Response('not json', 200))).failure,
        FailureReason.badResponse,
      );
      expect(
        (await answering(() => http.Response('{"five_hour":null}', 200)))
            .failure,
        FailureReason.badResponse,
      );
    });

    test('another 4xx or a redirect: unknown', () async {
      expect(
        (await answering(() => http.Response('', 404))).failure,
        FailureReason.unknown,
      );
    });

    test('connection error: network; hanging request: timeout', () async {
      writeCreds(token1);
      final net = await collector(
        MockClient((_) async => throw http.ClientException('x')),
        neverRun,
      ).collect();
      expect(net.failure, FailureReason.network);
      final slow = await collector(
        HangingClient(),
        neverRun,
        httpTimeout: const Duration(milliseconds: 50),
      ).collect();
      expect(slow.failure, FailureReason.timeout);
    });

    test('no credentials: auth', () async {
      final s = await collector(noHttp(), neverRun).collect();
      expect(s.failure, FailureReason.auth);
    });

    test('401 and no CLI: cliMissing', () async {
      writeCreds(token1);
      final s = await collector(
        MockClient((_) async => http.Response('', 401)),
        fakeRunner([], (c) async => throw ExecutableNotFound('claude')),
      ).collect(previous: previous);
      expect(s.failure, FailureReason.cliMissing);
    });

    test('401 and the CLI timed out: cliTimeout', () async {
      writeCreds(token1);
      final s = await collector(
        MockClient((_) async => http.Response('', 401)),
        fakeRunner([], (c) async => out('', exitCode: -1, timedOut: true)),
      ).collect(previous: previous);
      expect(s.failure, FailureReason.cliTimeout);
    });

    test('401 again after the CLI ran: auth', () async {
      final s = await refreshFlow(
        () => MockClient((_) async => http.Response('', 401)),
        cli: out('', exitCode: 1),
      );
      expect(s.failure, FailureReason.auth);
    });

    test('401, CLI ok, retry 429: rateLimited', () async {
      final s = await refreshFlow(
        () => MockClient(
          (_) async => http.Response('', 429, headers: {'retry-after': '12'}),
        ),
        cli: out('{"result":"nothing useful"}'),
      );
      expect(s.failure, FailureReason.rateLimited);
      expect(s.retryAfter, const Duration(seconds: 12));
    });

    test('success clears the reason', () async {
      final s = await answering(
        () => http.Response(fixture('claude_usage.json'), 200),
      );
      expect(s.status, SnapshotStatus.ok);
      expect(s.failure, isNull);
    });
  });
}

/// Routes each request to a client chosen per request and records the
/// Authorization header of every request.
class _SwitchClient extends http.BaseClient {
  final http.Client Function(http.BaseRequest req) pick;
  final tokens = <String?>[];
  _SwitchClient(this.pick);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    tokens.add(request.headers['Authorization']);
    return pick(request).send(request);
  }
}
