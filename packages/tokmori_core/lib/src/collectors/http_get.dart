import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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
///
/// With [maxBytes] the body is counted while it arrives (whatever
/// Content-Length says): past the cap the body is cancelled and none is
/// returned. The body of an answer other than 200 is never kept.
Future<HttpGetResult> boundedGet(
  http.Client client,
  Uri url,
  Map<String, String> headers,
  Duration timeout, {
  Future<void>? cancel,
  int? maxBytes,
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
    return await () async {
      final streamed = await client.send(request);
      final ok = streamed.statusCode == 200;
      final bytes = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in streamed.stream) {
        received += chunk.length;
        if (maxBytes != null && received > maxBytes) {
          // Leaving the loop cancels the body: nothing more is received.
          return HttpGetResult(streamed.statusCode, null);
        }
        // Another answer's body is read (within the cap) but not kept.
        if (ok) bytes.add(chunk);
      }
      if (!ok) return HttpGetResult(streamed.statusCode, null);
      final res = http.Response.bytes(
        bytes.takeBytes(),
        streamed.statusCode,
        headers: streamed.headers,
        request: streamed.request,
      );
      try {
        return HttpGetResult(res.statusCode, res.body);
      } on FormatException {
        // Bytes that are not text in the declared charset: no usable body.
        return HttpGetResult(res.statusCode, null);
      }
    }().timeout(timeout);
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
