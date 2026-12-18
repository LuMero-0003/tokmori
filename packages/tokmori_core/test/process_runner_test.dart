@TestOn('windows')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

/// Exercises [defaultProcessRunner] with Windows built-ins and the Dart VM
/// only. No real provider CLI is ever started.
void main() {
  final run = defaultProcessRunner();
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('tokmori_runner_'));
  tearDown(() => tmp.deleteSync(recursive: true));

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
    final list = await Process.run('tasklist', [
      '/FI',
      'PID eq $pid',
      '/NH',
      '/FO',
      'CSV',
    ]);
    expect(list.stdout.toString(), isNot(contains('"$pid"')));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('stopWhen stops reading and terminates the process', () async {
    final script = File(p.join(tmp.path, 'talk.dart'))
      ..writeAsStringSync('''
import 'dart:io';
Future<void> main() async {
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
  }, timeout: const Timeout(Duration(seconds: 60)));
}
