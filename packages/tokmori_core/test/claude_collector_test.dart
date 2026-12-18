import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/helpers.dart';

const token1 = 'sk-ant-oat01-FIRST-SECRET-TOKEN';
const token2 = 'sk-ant-oat01-SECOND-SECRET-TOKEN';

void main() {
  final now = DateTime.utc(2026, 12, 18, 12);
  late Directory home;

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
  tearDown(() => home.deleteSync(recursive: true));

  ClaudeCollector collector(http.Client client, ProcessRunner run) =>
      ClaudeCollector(
        client: client,
        run: run,
        homeDir: home.path,
        clock: () => now,
      );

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
        requests.single.url.toString(),
        'https://api.anthropic.com/api/oauth/usage',
      );
      expect(requests.single.headers['Authorization'], 'Bearer $token1');
      expect(requests.single.headers['anthropic-beta'], 'oauth-2025-04-20');
      expectNoToken(s);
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
      expect(tokens, ['Bearer $token1', 'Bearer $token2']);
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
      final s = await collector(
        MockClient((_) async => fail('no request expected')),
        neverRun,
      ).collect();
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, 'Claude Code에 로그인해 주세요');
      expect(s.windows, isEmpty);
    });

    test('credentials not JSON / missing token -> needsLogin', () async {
      final dir = Directory(p.join(home.path, '.claude'))..createSync();
      final f = File(p.join(dir.path, '.credentials.json'))
        ..writeAsStringSync('{{{');
      final c = collector(
        MockClient((_) async => fail('no request expected')),
        neverRun,
      );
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

    test('runner throwing anything else never escapes', () async {
      writeCreds(token1);
      final run = fakeRunner([], (c) async => throw StateError('boom'));
      final client = MockClient((_) async => http.Response('', 401));
      final s = await collector(client, run).collect();
      expect(s.status, isNot(SnapshotStatus.ok));
    });
  });
}
