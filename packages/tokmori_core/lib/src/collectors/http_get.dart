import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Status and body of a finished GET. [statusCode] is null when the
/// request failed or timed out; [body] is only set for a 200 whose body
/// decodes.
class HttpGetResult {
  final int? statusCode;
  final String? body;
  const HttpGetResult(this.statusCode, this.body);

  static const failed = HttpGetResult(null, null);
}

/// GET [url] without following redirects (a 3xx is returned as is, so
/// credentials in [headers] never reach another origin), bounded by
/// [timeout]. When the time is up the request is aborted through
/// [http.AbortableRequest], so the connection does not outlive the call;
/// likewise as soon as [cancel] completes. Never throws for network
/// errors, the timeout or a cancel.
Future<HttpGetResult> boundedGet(
  http.Client client,
  Uri url,
  Map<String, String> headers,
  Duration timeout, {
  Future<void>? cancel,
}) async {
  final abort = Completer<void>();
  void abortNow() {
    if (!abort.isCompleted) abort.complete();
  }

  final timer = Timer(timeout, abortNow);
  cancel?.then((_) => abortNow());
  final request = http.AbortableRequest('GET', url, abortTrigger: abort.future)
    ..followRedirects = false
    ..headers.addAll(headers);
  try {
    // The outer timeout also covers clients that ignore abortTrigger.
    final res = await () async {
      final streamed = await client.send(request);
      return http.Response.fromStream(streamed);
    }().timeout(timeout);
    if (res.statusCode != 200) return HttpGetResult(res.statusCode, null);
    final String body;
    try {
      body = res.body;
    } on FormatException {
      // Bytes that are not text in the declared charset: no usable body.
      return HttpGetResult(res.statusCode, null);
    }
    return HttpGetResult(res.statusCode, body);
  } on TimeoutException {
    abortNow();
    return HttpGetResult.failed;
  } on http.ClientException {
    // Includes RequestAbortedException.
    return HttpGetResult.failed;
  } on SocketException {
    return HttpGetResult.failed;
  } finally {
    timer.cancel();
  }
}
