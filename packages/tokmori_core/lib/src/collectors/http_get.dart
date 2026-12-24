import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models.dart';

/// Why a GET got no answer at all.
enum HttpFailure { network, timeout }

/// Status and body of a finished GET. [statusCode] is null when the
/// request failed or timed out ([failure] says which); [body] is only set
/// for a 200 whose body decodes. [retryAfter] is the answer's positive
/// Retry-After (seconds or an HTTP date), at most an hour; of the other
/// headers only those the caller named ([headers], lower case names).
class HttpGetResult {
  final int? statusCode;
  final String? body;
  final HttpFailure? failure;
  final Duration? retryAfter;
  final Map<String, String> headers;
  const HttpGetResult(
    this.statusCode,
    this.body, {
    this.failure,
    this.retryAfter,
    this.headers = const {},
  });

  static const failed = HttpGetResult(null, null, failure: HttpFailure.network);
  static const timedOut = HttpGetResult(
    null,
    null,
    failure: HttpFailure.timeout,
  );
}

const _maxRetryAfter = Duration(hours: 1);

/// The [FailureReason] of a GET that did not give usable data: no answer
/// ([failure]), 429, 5xx, 401/403, a 200 that could not be read, or
/// anything else.
FailureReason failureOfHttp(int? statusCode, HttpFailure? failure) =>
    switch (statusCode) {
      null =>
        failure == HttpFailure.timeout
            ? FailureReason.timeout
            : FailureReason.network,
      200 => FailureReason.badResponse,
      429 => FailureReason.rateLimited,
      401 || 403 => FailureReason.auth,
      >= 500 && < 600 => FailureReason.serverError,
      _ => FailureReason.unknown,
    };

/// A positive Retry-After [value] (delta seconds or an HTTP date, against
/// [now]), capped at an hour; null when missing, not positive or unreadable.
Duration? parseRetryAfter(String? value, DateTime now) {
  if (value == null) return null;
  final v = value.trim();
  Duration? d;
  final secs = int.tryParse(v);
  if (secs != null) {
    d = Duration(seconds: secs);
  } else {
    try {
      d = HttpDate.parse(v).difference(now.toUtc());
    } on FormatException {
      return null;
    } on HttpException {
      return null;
    }
  }
  if (d <= Duration.zero) return null;
  return d > _maxRetryAfter ? _maxRetryAfter : d;
}

/// Stops receiving a body that is not wanted. Cancelling closes the
/// response; an error while closing changes nothing for the caller (the
/// answer is already decided), so it is only noted.
void _discardBody(Stream<List<int>> body) {
  unawaited(
    body
        .listen(null, cancelOnError: true)
        .cancel()
        .catchError(
          (Object e) => stderr.writeln('http: body discard: ${e.runtimeType}'),
        ),
  );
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
/// returned. The body of an answer other than 200 is not read: its
/// status and Retry-After are returned as soon as the headers arrive.
///
/// [keepHeaders]: lower case names of answer headers to return.
Future<HttpGetResult> boundedGet(
  http.Client client,
  Uri url,
  Map<String, String> headers,
  Duration timeout, {
  Future<void>? cancel,
  int? maxBytes,
  DateTime? now,
  Set<String> keepHeaders = const {},
}) async {
  final abort = Completer<void>();
  void abortNow() {
    if (!abort.isCompleted) abort.complete();
  }

  var timeUp = false;
  final timer = Timer(timeout, () {
    timeUp = true;
    abortNow();
  });
  cancel?.then((_) => abortNow());
  final request = http.AbortableRequest('GET', url, abortTrigger: abort.future)
    ..followRedirects = false
    ..headers.addAll(headers);
  try {
    // The outer timeout also covers clients that ignore abortTrigger.
    return await () async {
      final streamed = await client.send(request);
      final kept = {
        for (final name in keepHeaders) name: ?streamed.headers[name],
      };
      if (streamed.statusCode != 200) {
        // Status and Retry-After are known from the headers; the body is
        // never kept, so it is not read either: a body that stalls or
        // breaks cannot turn a 429 into a network failure.
        final retryAfter = parseRetryAfter(
          streamed.headers['retry-after'],
          now ?? DateTime.now(),
        );
        _discardBody(streamed.stream);
        return HttpGetResult(
          streamed.statusCode,
          null,
          retryAfter: retryAfter,
          headers: kept,
        );
      }
      final bytes = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in streamed.stream) {
        received += chunk.length;
        if (maxBytes != null && received > maxBytes) {
          // Leaving the loop cancels the body: nothing more is received.
          return HttpGetResult(streamed.statusCode, null);
        }
        bytes.add(chunk);
      }
      final res = http.Response.bytes(
        bytes.takeBytes(),
        streamed.statusCode,
        headers: streamed.headers,
        request: streamed.request,
      );
      try {
        return HttpGetResult(res.statusCode, res.body, headers: kept);
      } on FormatException {
        // Bytes that are not text in the declared charset: no usable body.
        return HttpGetResult(res.statusCode, null);
      }
    }().timeout(timeout);
  } on TimeoutException {
    abortNow();
    return HttpGetResult.timedOut;
  } on http.ClientException {
    // Includes RequestAbortedException, also the one our own timer caused.
    return timeUp ? HttpGetResult.timedOut : HttpGetResult.failed;
  } on SocketException {
    return timeUp ? HttpGetResult.timedOut : HttpGetResult.failed;
  } finally {
    timer.cancel();
  }
}
