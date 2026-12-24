@TestOn('windows')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/src/collectors/process_runner.dart'
    show killProcessTree;
import 'package:tokmori_core/tokmori_core.dart';

import 'support/temp_tree.dart';

/// True when a process with [pid] is listed by `tasklist`. Fails the test
/// when `tasklist` itself fails, so a broken check cannot pass silently.
Future<bool> isAlive(Object pid) async {
  final list = await Process.run('tasklist', [
    '/FI',
    'PID eq $pid',
    '/NH',
    '/FO',
    'CSV',
  ]);
  expect(list.exitCode, 0, reason: 'tasklist must succeed');
  return list.stdout.toString().contains('"$pid"');
}

/// Best-effort cleanup for a pid a test started.
Future<void> forceKill(Object pid) =>
    Process.run('taskkill', ['/F', '/T', '/PID', '$pid']);

/// Exercises [defaultProcessRunner] with Windows built-ins and the Dart VM
/// only. No real provider CLI is ever started.
void main() {
  final run = defaultProcessRunner();
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('tokmori_runner_'));
  tearDown(() => deleteTempTree(tmp));

  test('missing executable -> ExecutableNotFound', () async {
    await expectLater(
      run('tokmori-definitely-not-installed-xyz', const []),
      throwsA(isA<ExecutableNotFound>()),
    );
    await expectLater(
      run(p.join(tmp.path, 'nope.exe'), const []),
      throwsA(isA<ExecutableNotFound>()),
    );
  });

  test(
    'runs a .cmd shim from PATH-less absolute path, passes env and cwd',
    () async {
      final shim = File(p.join(tmp.path, 'shim.cmd'))
        ..writeAsStringSync(
          '@echo off\r\necho %TOKMORI_X% %1\r\ncd\r\nexit /b 3\r\n',
        );
      final o = await run(
        shim.path,
        ['arg1'],
        environment: {'TOKMORI_X': 'hello'},
        workingDirectory: tmp.path,
      );
      expect(o.exitCode, 3);
      expect(o.timedOut, isFalse);
      expect(o.stdout, contains('hello arg1'));
      expect(
        o.stdout.toLowerCase(),
        contains(p.basename(tmp.path).toLowerCase()),
      );
    },
  );

  test('writes stdin and closes it', () async {
    final o = await run('findstr', ['^'], stdin: 'line one\nline two\n');
    expect(o.exitCode, 0);
    expect(o.stdout, contains('line one'));
    expect(o.stdout, contains('line two'));
  });

  test('hang -> killed at timeout, child process tree not leaked '
      '(Review Focus 3)', () async {
    // A Dart script that starts a long-running grandchild, prints its pid and
    // then hangs.
    final script = File(p.join(tmp.path, 'hang.dart'))
      ..writeAsStringSync('''
import 'dart:io';
Future<void> main() async {
  final child = await Process.start('ping', ['-n', '120', '127.0.0.1']);
  stdout.writeln('CHILD \${child.pid}');
  await stdout.flush();
  await Future<void>.delayed(const Duration(minutes: 5));
}
''');
    final sw = Stopwatch()..start();
    final o = await run(Platform.resolvedExecutable, [
      script.path,
    ], timeout: const Duration(seconds: 8));
    sw.stop();
    expect(o.timedOut, isTrue);
    expect(sw.elapsed, lessThan(const Duration(seconds: 30)));
    final match = RegExp(r'CHILD (\d+)').firstMatch(o.stdout);
    expect(match, isNotNull, reason: 'script should print its child pid');
    final pid = match!.group(1)!;
    // Give taskkill a moment to finish.
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(await isAlive(pid), isFalse);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('stopWhen stops reading and terminates the process', () async {
    final script = File(p.join(tmp.path, 'talk.dart'))
      ..writeAsStringSync('''
import 'dart:io';
Future<void> main() async {
  stdout.writeln('PID \$pid');
  stdout.writeln('{"id":1}');
  stdout.writeln('{"id":2,"result":{}}');
  await stdout.flush();
  await Future<void>.delayed(const Duration(minutes: 5));
}
''');
    final sw = Stopwatch()..start();
    final o = await run(
      Platform.resolvedExecutable,
      [script.path],
      timeout: const Duration(seconds: 40),
      stopWhen: (l) => l.contains('"id":2'),
    );
    expect(o.timedOut, isFalse);
    expect(o.exitCode, 0);
    expect(o.stdout, contains('"id":2'));
    expect(sw.elapsed, lessThan(const Duration(seconds: 30)));
    // review #17: the process is really gone, not just abandoned.
    final pid = RegExp(r'PID (\d+)').firstMatch(o.stdout)!.group(1)!;
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(await isAlive(pid), isFalse);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test(
    'review #3: a child that never reads a large stdin still times out',
    () async {
      final sw = Stopwatch()..start();
      // ping never reads stdin; 8 MiB cannot fit into the pipe buffer.
      final o = await run(
        'ping',
        ['-n', '60', '127.0.0.1'],
        stdin: 'x' * (8 * 1024 * 1024),
        timeout: const Duration(seconds: 3),
      );
      sw.stop();
      expect(o.timedOut, isTrue);
      expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'review #3: killProcessTree falls back to kill when taskkill fails',
    () async {
      final p = await Process.start('ping', ['-n', '60', '127.0.0.1']);
      final drain = p.stdout.drain<void>();
      await killProcessTree(p, taskkill: 'tokmori-no-such-taskkill-xyz');
      expect(await isAlive(p.pid), isFalse);
      await drain;
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test('review #4: a .cmd shim exits but its child keeps the pipes open -> '
      'returns and kills the child', () async {
    // 127.0.0.117 only marks this ping so the test can find it.
    final shim = File(p.join(tmp.path, 'orphan.cmd'))
      ..writeAsStringSync(
        '@echo off\r\nstart /b ping -n 120 127.0.0.117\r\necho started\r\n',
      );
    Future<List<String>> markedPings() async {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "Get-CimInstance Win32_Process -Filter \"Name='PING.EXE'\" | "
            "Where-Object { \$_.CommandLine -like '*127.0.0.117*' } | "
            r'ForEach-Object { $_.ProcessId }',
      ]);
      expect(r.exitCode, 0, reason: 'process query must succeed');
      return r.stdout
          .toString()
          .split(RegExp(r'\s+'))
          .where((l) => l.isNotEmpty)
          .toList();
    }

    final sw = Stopwatch()..start();
    final o = await run(
      shim.path,
      const [],
      timeout: const Duration(seconds: 40),
    );
    sw.stop();
    final left = await markedPings();
    for (final pid in left) {
      await forceKill(pid);
    }
    expect(o.timedOut, isFalse);
    expect(o.exitCode, 0);
    expect(o.stdout, contains('started'));
    expect(sw.elapsed, lessThan(const Duration(seconds: 30)));
    expect(left, isEmpty, reason: 'the orphaned child must be killed');
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('review #4: captured output is capped at 1 MiB per stream', () async {
    final script = File(p.join(tmp.path, 'flood.dart'))
      ..writeAsStringSync('''
import 'dart:io';
Future<void> main() async {
  final line = '\${'y' * 1023}\\n';
  for (var i = 0; i < 3 * 1024; i++) {
    stdout.write(line);
    stderr.write(line);
  }
  await stdout.flush();
  await stderr.flush();
}
''');
    final o = await run(Platform.resolvedExecutable, [
      script.path,
    ], timeout: const Duration(seconds: 40));
    expect(o.timedOut, isFalse);
    expect(o.exitCode, 0);
    // 1 MiB of output plus the truncation note.
    expect(o.stdout.length, lessThanOrEqualTo(1024 * 1024 + 100));
    expect(o.stdout.length, greaterThan(1000 * 1024));
    expect(o.stdout, endsWith('output truncated at 1048576 bytes'));
    expect(o.stderr.length, lessThanOrEqualTo(1024 * 1024 + 100));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('.cmd shim in a path with spaces', () async {
    final dir = Directory(p.join(tmp.path, 'with space'))..createSync();
    final shim = File(p.join(dir.path, 'tool.cmd'))
      ..writeAsStringSync('@echo off\r\necho shim says %1\r\n');
    final o = await run(shim.path, ['hi']);
    expect(o.exitCode, 0);
    expect(o.stdout, contains('shim says hi'));
  });

  test('PATH with an extensionless POSIX shim next to .cmd picks the .cmd', () {
    final dir = Directory(p.join(tmp.path, 'bin dir'))..createSync();
    File(p.join(dir.path, 'tool')).writeAsStringSync('#!/bin/sh\necho x\n');
    File(p.join(dir.path, 'tool.cmd')).writeAsStringSync('@echo x\r\n');
    final found = resolveExecutable(
      'tool',
      env: {'Path': dir.path, 'PATHEXT': '.COM;.EXE;.BAT;.CMD'},
    );
    expect(found, p.join(dir.path, 'tool.cmd'));
  });
  group('our key variable never reaches a child (review 0.3.1 M-2)', () {
    const marker = 'oc_sk_MARKER0123456789abcdef';

    test('childEnvironment drops it in any case and keeps the rest', () {
      final env = childEnvironment(
        {'Path': r'C:\x', 'tokenmori_opencode_go_key': marker, 'A': '1'},
        {'B': '2', openCodeGoKeyVariable: marker},
      );
      expect(env, {'Path': r'C:\x', 'A': '1', 'B': '2'});
    });

    test('keep: only the named variables of the parent, and overrides', () {
      final env = childEnvironment(
        {'Path': r'C:\x', 'A': '1', 'tokenmori_opencode_go_key': marker},
        {'B': '2'},
        keep: (n) => n.toUpperCase() != 'A',
      );
      expect(env, {'Path': r'C:\x', 'B': '2'});
    });

    test('a real child gets only what keepVariable accepts', () async {
      final out = await run(
        'cmd',
        ['/d', '/c', 'set'],
        environment: {'TM_SEEN': 'yes'},
        workingDirectory: tmp.path,
        keepVariable: (n) => n.toUpperCase() == 'SYSTEMROOT',
      );
      final text = out.stdout.toUpperCase();
      expect(out.exitCode, 0);
      expect(text.contains('SYSTEMROOT='), isTrue);
      expect(text.contains('TM_SEEN=YES'), isTrue);
      expect(text.contains('USERPROFILE='), isFalse);
    });

    test('a real child does not see it', () async {
      final out = await run(
        'cmd',
        ['/d', '/c', 'set'],
        environment: {openCodeGoKeyVariable: marker, 'TM_SEEN': 'yes'},
        workingDirectory: tmp.path,
      );
      // Booleans only: a failure must not print the whole environment.
      final text = out.stdout.toUpperCase();
      expect(out.exitCode, 0);
      expect(text.contains('TM_SEEN=YES'), isTrue, reason: 'overrides kept');
      expect(text.contains('SYSTEMROOT='), isTrue, reason: 'parent kept');
      expect(text.contains(marker.toUpperCase()), isFalse);
      expect(text.contains(openCodeGoKeyVariable), isFalse);
    });

    test(
      'nor do the helpers that end a child (review 2 I-4)',
      () async {
        // A stand-in taskkill that records whether it got the variable,
        // then fails so the child is killed directly.
        final probe = File(p.join(tmp.path, 'taskkill.bat'))
          ..writeAsStringSync(
            '@if defined $openCodeGoKeyVariable (echo seen>"%~dp0r.txt")'
            ' else (echo clean>"%~dp0r.txt")\r\n@exit /b 1\r\n',
          );
        final r = await Process.run(
          Platform.resolvedExecutable,
          [
            '--packages=${p.join('.dart_tool', 'package_config.json')}',
            p.join('test', 'support', 'kill_tree_probe.dart'),
            probe.path,
          ],
          environment: {openCodeGoKeyVariable: marker},
        );
        expect(r.exitCode, 0, reason: 'probe ran');
        final seen = File(p.join(tmp.path, 'r.txt')).readAsStringSync();
        expect(seen.trim(), 'clean');
      },
      skip: !Platform.isWindows,
      timeout: const Timeout(Duration(minutes: 1)),
    );
  });
}
