import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:tokmori_core/tokmori_core.dart';

String fixture(String name) =>
    File(p.join('test', 'fixtures', name)).readAsStringSync();

/// A recorded process invocation.
class RunCall {
  final String executable;
  final List<String> args;
  final String? stdin;
  final Map<String, String>? environment;
  final String? workingDirectory;
  final Duration timeout;
  RunCall(
    this.executable,
    this.args,
    this.stdin,
    this.environment,
    this.workingDirectory,
    this.timeout,
  );
}

/// Builds a fake [ProcessRunner] that records calls and answers with
/// [respond]. [respond] may throw (e.g. [ExecutableNotFound]).
ProcessRunner fakeRunner(
  List<RunCall> calls,
  Future<ProcessOutput> Function(RunCall call) respond,
) {
  return (
    String executable,
    List<String> args, {
    Duration timeout = const Duration(seconds: 30),
    Map<String, String>? environment,
    String? stdin,
    String? workingDirectory,
    bool Function(String line)? stopWhen,
  }) {
    final call = RunCall(
      executable,
      args,
      stdin,
      environment,
      workingDirectory,
      timeout,
    );
    calls.add(call);
    return respond(call);
  };
}

ProcessOutput out(String stdout, {int exitCode = 0, bool timedOut = false}) =>
    ProcessOutput(
      exitCode: exitCode,
      stdout: stdout,
      stderr: '',
      timedOut: timedOut,
    );

Future<ProcessOutput> neverRun(
  String executable,
  List<String> args, {
  Duration timeout = const Duration(seconds: 30),
  Map<String, String>? environment,
  String? stdin,
  String? workingDirectory,
  bool Function(String line)? stopWhen,
}) => throw StateError('runner must not be called');
