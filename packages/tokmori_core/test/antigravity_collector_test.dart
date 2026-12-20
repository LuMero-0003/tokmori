import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/helpers.dart';

void main() {
  expectNoForbiddenCalls();
  final now = DateTime.utc(2026, 12, 18, 12);
  final previous = ProviderSnapshot(
    provider: ProviderId.antigravity,
    windows: [UsageWindow(id: 'weekly', label: '주간', usedPercent: 20)],
    fetchedAt: DateTime.utc(2026, 12, 18, 11),
    status: SnapshotStatus.ok,
  );

  AntigravityCollector collector(
    ProcessRunner run, {
    List<String> candidates = const ['agy'],
  }) => AntigravityCollector(
    run: run,
    clock: () => now,
    executableCandidates: candidates,
  );

  group('parseAgyUsage', () {
    test('fixture -> one weekly window', () {
      final ws = parseAgyUsage(
        jsonDecode(fixture('agy_usage.json')) as Map<String, dynamic>,
      );
      expect(ws.length, 1);
      expect(ws.single.id, 'weekly');
      expect(ws.single.label, '주간');
      expect(ws.single.duration, const Duration(days: 7));
      expect(ws.single.usedPercent, closeTo(3.287, 0.01));
      expect(ws.single.resetAt, DateTime.utc(2026, 12, 24, 21, 19, 12));
    });

    test('top-level groups with camelCase keys parse the same', () {
      final ws = parseAgyUsage({
        'groups': [
          {
            'name': 'Gemini Models',
            'buckets': [
              {
                'window': 'weekly',
                'remainingFraction': 0.9671304225921631,
                'resetTime': '2026-12-24T21:19:12Z',
              },
            ],
          },
        ],
      });
      expect(ws.single.id, 'weekly');
      expect(ws.single.usedPercent, closeTo(3.287, 0.01));
      expect(ws.single.resetAt, DateTime.utc(2026, 12, 24, 21, 19, 12));
    });

    test('several groups and windows', () {
      final ws = parseAgyUsage({
        'groups': [
          {
            'name': 'Gemini Models',
            'buckets': [
              {'window': 'weekly', 'remaining_fraction': 0.5},
              {'window': '5h', 'remaining_fraction': 1},
            ],
          },
          {
            'name': 'Claude Models',
            'buckets': [
              {'window': '24h', 'remaining_fraction': 0.25},
              {'window': 'weekly', 'remaining_fraction': 0.1},
            ],
          },
        ],
      });
      expect(ws.map((w) => (w.id, w.label, w.usedPercent, w.duration)), [
        ('weekly', '주간', 50.0, const Duration(days: 7)),
        ('5h', '5시간', 0.0, const Duration(hours: 5)),
        (
          '24h:claude-models',
          '24시간 · Claude Models',
          75.0,
          const Duration(hours: 24),
        ),
        (
          'weekly:claude-models',
          '주간 · Claude Models',
          90.0,
          const Duration(days: 7),
        ),
      ]);
    });

    test('review #9: remaining fraction outside 0..1 is skipped', () {
      expect(
        parseAgyUsage({
          'groups': [
            {
              'name': 'A',
              'buckets': [
                {'window': 'weekly', 'remaining_fraction': 97},
                {'window': '5h', 'remaining_fraction': -0.5},
                {'window': '24h', 'remaining_fraction': 0},
              ],
            },
          ],
        }).map((w) => (w.id, w.usedPercent)),
        [('24h', 100.0)],
      );
    });

    test('review #13: an empty first group does not scope the real one', () {
      final ws = parseAgyUsage({
        'groups': [
          {'name': 'Empty', 'buckets': []},
          {
            'name': 'Unreadable',
            'buckets': [
              {'window': 'monthly', 'remaining_fraction': 0.5},
            ],
          },
          {
            'name': 'Gemini Models',
            'buckets': [
              {'window': 'weekly', 'remaining_fraction': 0.5},
            ],
          },
          {
            'name': 'Claude Models',
            'buckets': [
              {'window': 'weekly', 'remaining_fraction': 0.25},
            ],
          },
        ],
      });
      expect(ws.map((w) => (w.id, w.label)), [
        ('weekly', '주간'),
        ('weekly:claude-models', '주간 · Claude Models'),
      ]);
    });

    test('unexpected shapes are skipped (Review Focus 4)', () {
      expect(parseAgyUsage({}), isEmpty);
      expect(parseAgyUsage({'groups': 'x'}), isEmpty);
      expect(
        parseAgyUsage({
          'groups': [
            null,
            {'buckets': null},
            {
              'name': 'A',
              'buckets': [
                {'window': 'monthly', 'remaining_fraction': 0.5},
                {'window': 'weekly', 'remaining_fraction': null},
                {
                  'window': 'weekly',
                  'remaining_fraction': 0.4,
                  'reset_time': 7,
                },
              ],
            },
          ],
        }).map((w) => (w.id, w.resetAt)),
        [('weekly', null)],
      );
    });
  });

  group('AntigravityCollector', () {
    test('usage --json ok, env and cwd', () async {
      final calls = <RunCall>[];
      final run = fakeRunner(
        calls,
        (c) async => out(fixture('agy_usage.json')),
      );
      final s = await collector(run).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(s.provider, ProviderId.antigravity);
      expect(s.windows.single.id, 'weekly');
      expect(s.fetchedAt, now);
      expect(calls.single.args, ['usage', '--json']);
      expect(calls.single.environment, {'AGY_CLI_DISABLE_AUTO_UPDATE': 'true'});
      expect(calls.single.workingDirectory, Directory.systemTemp.path);
      expect(calls.single.timeout, const Duration(seconds: 90));
    });

    test('noise around the JSON is tolerated', () async {
      final run = fakeRunner(
        [],
        (c) async => out('Checking...\n${fixture('agy_usage.json')}\nbye\n'),
      );
      expect((await collector(run).collect()).status, SnapshotStatus.ok);
    });

    test('first command exit 2 -> second command with exact args', () async {
      final calls = <RunCall>[];
      final run = fakeRunner(calls, (c) async {
        if (c.args.first == 'usage') return out('unknown command', exitCode: 2);
        return out(fixture('agy_usage.json'));
      });
      final s = await collector(run).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(calls.length, 2);
      expect(calls[1].executable, 'agy');
      expect(calls[1].args, [
        '-p',
        '/usage',
        '--output-format',
        'json',
        '--print-timeout',
        '30s',
      ]);
      expect(calls[1].timeout, const Duration(seconds: 45));
      expect(calls[1].environment, {'AGY_CLI_DISABLE_AUTO_UPDATE': 'true'});
      expect(calls[1].workingDirectory, Directory.systemTemp.path);
    });

    test('first JSON without groups -> second command', () async {
      final calls = <RunCall>[];
      final run = fakeRunner(calls, (c) async {
        if (c.args.first == 'usage') return out('{"status":"SUCCESS"}');
        return out(fixture('agy_usage.json'));
      });
      expect((await collector(run).collect()).status, SnapshotStatus.ok);
      expect(calls.length, 2);
    });

    test('candidates are tried in order', () async {
      final calls = <RunCall>[];
      final run = fakeRunner(calls, (c) async {
        if (c.executable == 'agy') throw ExecutableNotFound('agy');
        return out(fixture('agy_usage.json'));
      });
      final s = await collector(
        run,
        candidates: ['agy', r'C:\x\agy.exe'],
      ).collect();
      expect(s.status, SnapshotStatus.ok);
      expect(calls.map((c) => c.executable), ['agy', r'C:\x\agy.exe']);
    });

    test('ExecutableNotFound -> notInstalled (Review Focus 2)', () async {
      final run = fakeRunner(
        [],
        (c) async => throw ExecutableNotFound(c.executable),
      );
      final s = await collector(run, candidates: ['agy', 'b']).collect();
      expect(s.status, SnapshotStatus.notInstalled);
      expect(s.message, 'Antigravity CLI(agy)를 설치해 주세요');
      expect(s.failure, FailureReason.cliMissing);
    });

    test(
      'review #8: truncated JSON from the first command -> second command',
      () async {
        for (final broken in [
          'Checking...\n{"command":',
          'x } y {',
          '{',
          '}{',
        ]) {
          final calls = <RunCall>[];
          final run = fakeRunner(calls, (c) async {
            if (c.args.first == 'usage') return out(broken);
            return out(fixture('agy_usage.json'));
          });
          final s = await collector(run).collect();
          expect(s.status, SnapshotStatus.ok, reason: broken);
          expect(calls.length, 2, reason: broken);
        }
      },
    );

    test(
      'review #6: a failing second command is never taken as usage',
      () async {
        final calls = <RunCall>[];
        final run = fakeRunner(calls, (c) async {
          if (c.args.first == 'usage') return out('boom', exitCode: 2);
          return out(fixture('agy_usage.json'), exitCode: 1);
        });
        final s = await collector(run).collect(previous: previous);
        expect(calls.length, 2);
        expect(s.status, SnapshotStatus.stale);
        expect(s.windows, previous.windows);
      },
    );

    test(
      'review #9: out-of-range remaining_fraction -> error, keeps previous',
      () async {
        final prev87 = ProviderSnapshot(
          provider: ProviderId.antigravity,
          windows: [UsageWindow(id: 'weekly', label: '주간', usedPercent: 87)],
          fetchedAt: DateTime.utc(2026, 12, 18, 11),
          status: SnapshotStatus.ok,
        );
        final run = fakeRunner(
          [],
          (c) async => out(
            jsonEncode({
              'groups': [
                {
                  'name': 'A',
                  'buckets': [
                    {'window': 'weekly', 'remaining_fraction': 97},
                  ],
                },
              ],
            }),
          ),
        );
        final s = await collector(run).collect(previous: prev87);
        expect(s.status, SnapshotStatus.error);
        expect(s.windows, prev87.windows);
      },
    );

    test('no candidates at all -> notInstalled', () async {
      final s = await collector(neverRun, candidates: const []).collect();
      expect(s.status, SnapshotStatus.notInstalled);
    });

    test('timedOut -> stale keeping previous (Review Focus 3)', () async {
      final calls = <RunCall>[];
      final run = fakeRunner(
        calls,
        (c) async => out('', exitCode: -1, timedOut: true),
      );
      final s = await collector(run).collect(previous: previous);
      expect(s.status, SnapshotStatus.stale);
      expect(s.windows, previous.windows);
      expect(s.fetchedAt, previous.fetchedAt);
      expect(s.failure, FailureReason.cliTimeout);
    });

    test('login hint and no groups -> needsLogin', () async {
      final run = fakeRunner(
        [],
        (c) async =>
            out('Error: not authenticated. Please log in.', exitCode: 1),
      );
      final s = await collector(run).collect(previous: previous);
      expect(s.status, SnapshotStatus.needsLogin);
      expect(s.message, 'agy를 실행해 로그인해 주세요');
      expect(s.windows, previous.windows);
    });

    test('garbage from both -> stale', () async {
      final run = fakeRunner([], (c) async => out('???', exitCode: 1));
      final s = await collector(run).collect();
      expect(s.status, SnapshotStatus.stale);
    });

    test('groups present but nothing readable -> error', () async {
      final run = fakeRunner(
        [],
        (c) async => out(
          jsonEncode({
            'groups': [
              {
                'name': 'A',
                'buckets': [
                  {'window': 'monthly', 'remaining_fraction': 0.5},
                ],
              },
            ],
          }),
        ),
      );
      final s = await collector(run).collect(previous: previous);
      expect(s.status, SnapshotStatus.error);
      expect(s.windows, previous.windows);
    });

    test('runner throwing something else never escapes', () async {
      final run = fakeRunner([], (c) async => throw StateError('x'));
      final s = await collector(run).collect();
      expect(s.status, SnapshotStatus.stale);
    });
  });
}
