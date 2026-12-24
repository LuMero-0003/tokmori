import 'collectors/http_get.dart';

/// The answer headers [githubLimit] looks at, for `boundedGet`.
const githubLimitHeaders = {'x-ratelimit-remaining', 'x-ratelimit-reset'};

/// Whether GitHub refused with [r], had at [now], because of too many
/// requests; `wait` is how long it said (at most an hour), if it did.
({bool limited, Duration? wait}) githubLimit(HttpGetResult r, DateTime now) {
  if (r.statusCode != 403 && r.statusCode != 429) {
    return (limited: false, wait: null);
  }
  final spent = r.headers['x-ratelimit-remaining'] == '0';
  return (
    // 403 also has other reasons.
    limited: r.statusCode == 429 || spent || r.retryAfter != null,
    wait:
        r.retryAfter ??
        (spent ? _until(r.headers['x-ratelimit-reset'], now) : null),
  );
}

/// GitHub gives the reset as seconds since 1970.
Duration? _until(String? reset, DateTime now) {
  final at = int.tryParse(reset ?? '');
  return at == null
      ? null
      : parseRetryAfter('${at - now.millisecondsSinceEpoch ~/ 1000}', now);
}
