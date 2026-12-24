import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'opencode_go_collector.dart' show openCodeGoKeyVariable;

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
///
/// With [keepVariable] the child gets only the parent's variables whose
/// name it returns true for (and [environment]).
typedef ProcessRunner = Future<ProcessOutput> Function(
  String executable,
  List<String> args, {
  Duration timeout,
  Map<String, String>? environment,
  String? stdin,
  String? workingDirectory,
  bool Function(String line)? stopWhen,
  bool Function(String name)? keepVariable,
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

/// Variables no child process gets: the app's own secrets, which no CLI
/// uses. (`DEEPSEEK_API_KEY` stays: the user's Claude Code or Codex setup
/// may name it.)
const _childSecretVariables = {openCodeGoKeyVariable};

/// The environment of a child: [parent] (only the names [keep] accepts,
/// when given) with [overrides], minus [_childSecretVariables] (names
/// compared ignoring case, as Windows does).
Map<String, String> childEnvironment(
  Map<String, String> parent,
  Map<String, String>? overrides, {
  bool Function(String name)? keep,
}) {
  final env = <String, String>{};
  for (final e in [
    ...parent.entries.where((e) => keep == null || keep(e.key)),
    ...?overrides?.entries,
  ]) {
    final name = e.key.toUpperCase();
    if (_childSecretVariables.contains(name)) continue;
    // An override replaces the parent's value whatever its case.
    env.removeWhere((k, _) => k.toUpperCase() == name);
    env[e.key] = e.value;
  }
  return env;
}

/// Captured output per stream is truncated after this many bytes; the rest
/// is read and dropped so the child never blocks on a full pipe.
const maxCapturedBytes = 1024 * 1024;

/// How long to wait for stdout/stderr to close after the process exited.
const _pipeGrace = Duration(seconds: 2);

/// Limit for each helper command (taskkill, the orphan query).
const _helperTimeout = Duration(seconds: 10);

Future<ProcessOutput> _run(
  String executable,
  List<String> args, {
  Duration timeout = const Duration(seconds: 30),
  Map<String, String>? environment,
  String? stdin,
  String? workingDirectory,
  bool Function(String line)? stopWhen,
  bool Function(String name)? keepVariable,
}) async {
  final resolved = resolveExecutable(executable);
  if (resolved == null) throw ExecutableNotFound(executable);
  final ext = p.extension(resolved).toLowerCase();
  final viaShell = Platform.isWindows && (ext == '.cmd' || ext == '.bat');

  // One deadline for the whole run, started before the process so that
  // feeding stdin cannot postpone it.
  final deadline = Completer<void>();
  final timer = Timer(timeout, deadline.complete);
  final startedAt = DateTime.now().toUtc();

  final Process process;
  try {
    process = await Process.start(
      resolved,
      args,
      environment: childEnvironment(
        Platform.environment,
        environment,
        keep: keepVariable,
      ),
      includeParentEnvironment: false,
      workingDirectory: workingDirectory,
      runInShell: viaShell,
    );
  } on ProcessException catch (e) {
    timer.cancel();
    // errorCode 2 = file not found (ENOENT / ERROR_FILE_NOT_FOUND).
    if (e.errorCode == 2) throw ExecutableNotFound(executable);
    rethrow;
  }

  final out = _Capture();
  final err = _Capture();
  final stopped = Completer<void>();
  final pending = StringBuffer();
  void onOut(String chunk) {
    if (stopWhen == null || stopped.isCompleted) return;
    pending.write(chunk);
    final lines = pending.toString().split('\n');
    pending
      ..clear()
      ..write(lines.removeLast());
    if (lines.any((l) => stopWhen(l.trimRight()))) stopped.complete();
  }

  final outSub = out.listen(process.stdout, onOut);
  final errSub = err.listen(process.stderr, null);
  final pipesClosed = Future.wait([
    outSub.asFuture<void>(),
    errSub.asFuture<void>(),
  ]);

  // Not awaited before the deadline: a child that never reads stdin must
  // not keep us from timing out.
  unawaited(_feedStdin(process, stdin, err));

  Future<void> cancelPipes() async {
    await outSub.cancel();
    await errSub.cancel();
  }

  ProcessOutput result(int code, {bool timedOut = false}) => ProcessOutput(
    exitCode: code,
    stdout: out.text,
    stderr: err.text,
    timedOut: timedOut,
  );

  final outcome = await Future.any<_Outcome>([
    process.exitCode.then(_Exited.new),
    stopped.future.then((_) => const _Stopped()),
    deadline.future.then((_) => const _TimedOut()),
  ]);
  timer.cancel();

  switch (outcome) {
    case _Stopped():
      await killProcessTree(process);
      await cancelPipes();
      return result(0);
    case _TimedOut():
      await killProcessTree(process);
      await cancelPipes();
      return result(-1, timedOut: true);
    case _Exited(:final code):
      // Grandchildren may keep the pipes open; do not wait forever for them.
      var closed = true;
      await pipesClosed.timeout(
        _pipeGrace,
        onTimeout: () {
          closed = false;
          return const [];
        },
      );
      if (!closed && Platform.isWindows) {
        await _killOrphans(process.pid, startedAt);
      }
      await cancelPipes();
      return result(code);
  }
}

Future<void> _feedStdin(Process process, String? stdin, _Capture err) async {
  try {
    if (stdin != null) process.stdin.write(stdin);
    await process.stdin.close();
  } on Object catch (e) {
    // The process may exit (or be killed) before reading stdin. Its exit
    // code and output still describe what happened; note it in stderr.
    err.note('[tokmori] stdin write failed: ${e.runtimeType}');
  }
}

sealed class _Outcome {
  const _Outcome();
}

class _Exited extends _Outcome {
  final int code;
  const _Exited(this.code);
}

class _Stopped extends _Outcome {
  const _Stopped();
}

class _TimedOut extends _Outcome {
  const _TimedOut();
}

/// Decodes one output stream, keeping at most [maxCapturedBytes] bytes.
class _Capture {
  final _buf = StringBuffer();
  var _bytes = 0;
  var _truncated = false;

  String get text => _truncated
      ? '$_buf\n[tokmori] output truncated at $maxCapturedBytes bytes'
      : _buf.toString();

  void note(String line) => _buf.writeln(line);

  StreamSubscription<String> listen(
    Stream<List<int>> stream,
    void Function(String chunk)? onChunk,
  ) {
    final capped = stream
        .map((chunk) {
          final room = maxCapturedBytes - _bytes;
          if (room <= 0) {
            _truncated = true;
            return const <int>[];
          }
          if (chunk.length > room) {
            _truncated = true;
            _bytes = maxCapturedBytes;
            return chunk.sublist(0, room);
          }
          _bytes += chunk.length;
          return chunk;
        })
        .where((c) => c.isNotEmpty);
    return capped.transform(const Utf8Decoder(allowMalformed: true)).listen((
      s,
    ) {
      _buf.write(s);
      onChunk?.call(s);
    });
  }
}

/// Runs a Windows helper (taskkill, PowerShell) with the child environment
/// (no app secrets), for at most [_helperTimeout].
Future<ProcessResult> _runHelper(String executable, List<String> args) =>
    Process.run(
      executable,
      args,
      environment: childEnvironment(Platform.environment, null),
      includeParentEnvironment: false,
    ).timeout(_helperTimeout);

/// Kills [process] and its descendants (`taskkill /T /F` on Windows), then
/// waits briefly for it to exit. Never throws: when [taskkill] cannot be
/// run, fails or hangs, the process itself is killed directly.
Future<void> killProcessTree(
  Process process, {
  String taskkill = 'taskkill',
}) async {
  if (Platform.isWindows) {
    var treeKilled = false;
    try {
      final r = await _runHelper(taskkill, [
        '/T',
        '/F',
        '/PID',
        '${process.pid}',
      ]);
      treeKilled = r.exitCode == 0;
    } on TimeoutException {
      treeKilled = false;
    } on ProcessException {
      treeKilled = false;
    }
    if (!treeKilled) process.kill(ProcessSignal.sigkill);
  } else {
    process.kill(ProcessSignal.sigkill);
  }
  await process.exitCode.timeout(
    const Duration(seconds: 5),
    onTimeout: () => -1,
  );
}

/// Best effort for Windows: after [parentPid] exited while its children
/// still hold our pipes, kills the trees of its direct children that were
/// created after [since]. Skipped when [parentPid] is in use again, so a
/// reused pid never leads to killing unrelated processes.
Future<void> _killOrphans(int parentPid, DateTime since) async {
  final script =
      "if (Get-Process -Id $parentPid -ErrorAction SilentlyContinue) { exit 0 }; "
      "\$since = [datetime]::Parse('${since.toIso8601String()}')"
      ".ToUniversalTime().AddSeconds(-1); "
      "Get-CimInstance Win32_Process -Filter 'ParentProcessId=$parentPid' | "
      r"Where-Object { $_.CreationDate.ToUniversalTime() -ge $since } | "
      r"ForEach-Object { $_.ProcessId }";
  final List<int> pids;
  try {
    final r = await _runHelper('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      script,
    ]);
    if (r.exitCode != 0) return;
    pids = [
      for (final line in r.stdout.toString().split(RegExp(r'\s+')))
        ?int.tryParse(line),
    ];
  } on TimeoutException {
    return; // Could not list them in time; nothing more can be done safely.
  } on ProcessException {
    return; // No PowerShell: the orphans cannot be found.
  }
  for (final pid in pids) {
    try {
      await _runHelper('taskkill', ['/T', '/F', '/PID', '$pid']);
    } on TimeoutException {
      continue; // Try the remaining children.
    } on ProcessException {
      return; // taskkill missing: the others would fail the same way.
    }
  }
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
