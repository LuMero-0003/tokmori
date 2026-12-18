import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class ProcessOutput {
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;

  const ProcessOutput({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    this.timedOut = false,
  });
}

/// Runs a process to completion. Throws [ExecutableNotFound] when
/// [executable] cannot be resolved. On timeout the process tree is killed and
/// an output with `timedOut: true` is returned (never throws for a timeout).
///
/// [stdin] is written and then stdin is closed. When [stopWhen] returns true
/// for a complete stdout line, reading stops, the process tree is terminated
/// and the output so far (including that line) is returned with exit code 0.
typedef ProcessRunner = Future<ProcessOutput> Function(
  String executable,
  List<String> args, {
  Duration timeout,
  Map<String, String>? environment,
  String? stdin,
  String? workingDirectory,
  bool Function(String line)? stopWhen,
});

class ExecutableNotFound implements Exception {
  final String? executable;
  ExecutableNotFound([this.executable]);

  @override
  String toString() => 'ExecutableNotFound($executable)';
}

/// The real runner on `dart:io`.
///
/// - Resolves bare names through `PATH` (+ `PATHEXT` on Windows) and throws
///   [ExecutableNotFound] instead of letting the shell print an error.
/// - `.cmd` / `.bat` shims run through the shell.
/// - On timeout kills the whole tree (`taskkill /T /F` on Windows).
ProcessRunner defaultProcessRunner() => _run;

Future<ProcessOutput> _run(
  String executable,
  List<String> args, {
  Duration timeout = const Duration(seconds: 30),
  Map<String, String>? environment,
  String? stdin,
  String? workingDirectory,
  bool Function(String line)? stopWhen,
}) async {
  final resolved = resolveExecutable(executable);
  if (resolved == null) throw ExecutableNotFound(executable);
  final ext = p.extension(resolved).toLowerCase();
  final viaShell = Platform.isWindows && (ext == '.cmd' || ext == '.bat');

  final Process process;
  try {
    process = await Process.start(
      resolved,
      args,
      environment: environment,
      workingDirectory: workingDirectory,
      runInShell: viaShell,
    );
  } on ProcessException catch (e) {
    // errorCode 2 = file not found (ENOENT / ERROR_FILE_NOT_FOUND).
    if (e.errorCode == 2) throw ExecutableNotFound(executable);
    rethrow;
  }

  final out = StringBuffer();
  final err = StringBuffer();
  final stopped = Completer<void>();
  final pending = StringBuffer();
  void onOut(String chunk) {
    out.write(chunk);
    if (stopWhen == null || stopped.isCompleted) return;
    pending.write(chunk);
    final lines = pending.toString().split('\n');
    pending
      ..clear()
      ..write(lines.removeLast());
    if (lines.any((l) => stopWhen(l.trimRight()))) stopped.complete();
  }

  final outDone = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(onOut)
      .asFuture<void>();
  final errDone = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen(err.write)
      .asFuture<void>();

  try {
    if (stdin != null) process.stdin.write(stdin);
    await process.stdin.close();
  } on Object catch (e) {
    // The process may exit before reading stdin. Its exit code and output
    // still describe what happened; note the failure in stderr.
    err.writeln('[tokmori] stdin write failed: ${e.runtimeType}');
  }

  try {
    final first = await Future.any<int?>([
      process.exitCode,
      stopped.future.then((_) => null),
    ]).timeout(timeout);
    if (first == null) {
      await _killTree(process);
      return ProcessOutput(
        exitCode: 0,
        stdout: out.toString(),
        stderr: err.toString(),
      );
    }
    final code = first;
    // Grandchildren may keep the pipes open; do not wait forever for them.
    await Future.wait([outDone, errDone])
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    return ProcessOutput(
      exitCode: code,
      stdout: out.toString(),
      stderr: err.toString(),
    );
  } on TimeoutException {
    await _killTree(process);
    return ProcessOutput(
      exitCode: -1,
      stdout: out.toString(),
      stderr: err.toString(),
      timedOut: true,
    );
  }
}

Future<void> _killTree(Process process) async {
  if (Platform.isWindows) {
    final r = await Process.run('taskkill', [
      '/T',
      '/F',
      '/PID',
      '${process.pid}',
    ]);
    if (r.exitCode != 0) process.kill(ProcessSignal.sigkill);
  } else {
    process.kill(ProcessSignal.sigkill);
  }
  await process.exitCode.timeout(
    const Duration(seconds: 5),
    onTimeout: () => -1,
  );
}

/// Absolute path for [executable], or null if it cannot be found.
String? resolveExecutable(String executable, {Map<String, String>? env}) {
  final environment = env ?? Platform.environment;
  final List<String> exts;
  if (Platform.isWindows) {
    final pathExt = (_envValue(environment, 'PATHEXT') ?? '.COM;.EXE;.BAT;.CMD')
        .split(';')
        .where((e) => e.isNotEmpty)
        .map((e) => e.toLowerCase())
        .toList();
    // A bare `claude` next to `claude.cmd` is usually a POSIX shell script
    // that Windows cannot start, so only try the name as-is when it already
    // carries an executable extension.
    final hasExt = pathExt.contains(p.extension(executable).toLowerCase());
    exts = [if (hasExt) '', ...pathExt];
  } else {
    exts = [''];
  }

  String? firstExisting(String base) {
    for (final ext in exts) {
      final candidate = '$base$ext';
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  if (p.isAbsolute(executable) || executable.contains(RegExp(r'[\\/]'))) {
    return firstExisting(executable);
  }
  final path = _envValue(environment, 'PATH') ?? '';
  for (final dir in path.split(Platform.isWindows ? ';' : ':')) {
    if (dir.trim().isEmpty) continue;
    final found = firstExisting(p.join(dir.trim(), executable));
    if (found != null) return found;
  }
  return null;
}

/// Environment lookup that is case-insensitive on Windows.
String? _envValue(Map<String, String> env, String key) {
  final direct = env[key];
  if (direct != null || !Platform.isWindows) return direct;
  for (final e in env.entries) {
    if (e.key.toUpperCase() == key) return e.value;
  }
  return null;
}
