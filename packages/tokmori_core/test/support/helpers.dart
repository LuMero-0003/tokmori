import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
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
  final bool Function(String name)? keepVariable;
  RunCall(
    this.executable,
    this.args,
    this.stdin,
    this.environment,
    this.workingDirectory,
    this.timeout, [
    this.keepVariable,
  ]);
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
    bool Function(String name)? keepVariable,
  }) {
    final call = RunCall(
      executable,
      args,
      stdin,
      environment,
      workingDirectory,
      timeout,
      keepVariable,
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

/// Calls of [neverRun] since the last [expectNoForbiddenCalls]. Collectors
/// swallow exceptions, so throwing alone cannot prove "never called".
int neverRunCalls = 0;

/// Requests sent through [noHttp] clients since the last
/// [expectNoForbiddenCalls].
int noHttpCalls = 0;

Future<ProcessOutput> neverRun(
  String executable,
  List<String> args, {
  Duration timeout = const Duration(seconds: 30),
  Map<String, String>? environment,
  String? stdin,
  String? workingDirectory,
  bool Function(String line)? stopWhen,
  bool Function(String name)? keepVariable,
}) {
  neverRunCalls++;
  throw StateError('runner must not be called');
}

/// A client that must not be used; counts attempts in [noHttpCalls].
http.Client noHttp() => _CountingClient();

class _CountingClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    noHttpCalls++;
    throw StateError('http must not be called');
  }
}

/// Registers a tearDown that fails the test when [neverRun] or [noHttp]
/// was used, and resets the counters before each test.
void expectNoForbiddenCalls() {
  setUp(() {
    neverRunCalls = 0;
    noHttpCalls = 0;
  });
  tearDown(() {
    expect(neverRunCalls, 0, reason: 'neverRun was called');
    expect(noHttpCalls, 0, reason: 'noHttp client was called');
  });
}

/// A client whose requests never complete on their own. It honours
/// [http.Abortable.abortTrigger] like `IOClient` does and records whether
/// each request was aborted. With [sendHeaders] the status line arrives
/// at once and only the body hangs.
class HangingClient extends http.BaseClient {
  final bool sendHeaders;
  final requests = <http.BaseRequest>[];
  int aborted = 0;
  HangingClient({this.sendHeaders = false});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    final trigger = request is http.Abortable ? request.abortTrigger : null;
    if (sendHeaders) {
      final body = StreamController<List<int>>();
      trigger?.then((_) {
        aborted++;
        body
          ..addError(http.RequestAbortedException(request.url))
          ..close();
      });
      return Future.value(http.StreamedResponse(body.stream, 200));
    }
    final c = Completer<http.StreamedResponse>();
    trigger?.then((_) {
      aborted++;
      c.completeError(http.RequestAbortedException(request.url));
    });
    return c.future;
  }
}
