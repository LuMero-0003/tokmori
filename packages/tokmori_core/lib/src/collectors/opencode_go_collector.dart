import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../models.dart';
import 'collector.dart';
import 'consent_gate.dart';
import 'http_get.dart';

/// The documented usage endpoint of OpenCode Go
/// (https://opencode.ai/docs/console/go, "Usage"). Only this URL is asked;
/// redirects are never followed.
const openCodeGoUsageUrl = 'https://opencode.ai/inference/go/v1/usage';

/// Our own variable for the key (OpenCode documents none for Go).
const openCodeGoKeyVariable = 'TOKENMORI_OPENCODE_GO_KEY';

const openCodeGoNoKeyMessage = '키가 필요해요';
const openCodeGoReenterMessage = '키를 다시 입력해 주세요';
const openCodeGoRejectedMessage = '키가 거절됐어요';
const openCodeGoNotSubscribedMessage = 'Go 구독이 필요해요';
const openCodeGoRetryMessage = '잠시 후 다시 시도해요';
const openCodeGoUnreadableMessage = '사용량을 못 읽었어요';
const openCodeGoOffMessage = '꺼져 있어요';

const _httpTimeout = Duration(seconds: 15);

/// A response larger than this is not read (the documented one is tiny).
const _maxBody = 64 * 1024;

/// The longest key the app accepts.
const _maxKey = 512;

/// No request with a key that was refused for this long.
const _rejectedWait = Duration(minutes: 30);

/// No request with a key Go does not cover for this long.
const _notSubscribedWait = Duration(minutes: 60);

/// A successful check stands in for the first poll this long.
const _checkFreshFor = Duration(minutes: 2);

/// A key lookup: the key, or none; [unreadable]: a saved key exists but
/// cannot be decrypted on this PC. [toString] never shows the key, so it
/// cannot reach a log, an error or a diagnostics dump.
class OpenCodeGoKey {
  const OpenCodeGoKey(this.key, {this.unreadable = false});
  const OpenCodeGoKey.none({this.unreadable = false}) : key = null;

  final String? key;
  final bool unreadable;

  @override
  String toString() =>
      'OpenCodeGoKey(${key == null ? 'none' : 'hidden'}'
      '${unreadable ? ', unreadable' : ''})';
}

/// Where the key comes from (saved, then the variable).
abstract class OpenCodeGoKeySource {
  /// Must stop (return no key) as soon as [proceed] says no.
  Future<OpenCodeGoKey> lookupKey({bool Function()? proceed});
}

/// Not empty, printable ASCII without spaces, at most 512 characters
/// (after trimming). No prefix is required: service account keys work too.
bool isPlausibleOpenCodeGoKey(String raw) {
  final key = raw.trim();
  if (key.isEmpty || key.length > _maxKey) return false;
  for (final c in key.codeUnits) {
    if (c <= 0x20 || c >= 0x7f) return false;
  }
  return true;
}

const _windows = {
  'rolling': ('5h', '5시간', Duration(hours: 5)),
  'weekly': ('7d', '주간', Duration(days: 7)),
  'monthly': ('30d', '월간', Duration(days: 30)),
};

final _isoTime = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?'
  r'(Z|([+-])(\d{2}):(\d{2}))$',
);

/// An ISO 8601 time with a zone; null for anything looser or impossible
/// (no zone, a space instead of `T`, February 30, hour 24).
DateTime? _strictTime(Object? v) {
  if (v is! String || v.length > 40) return null;
  final m = _isoTime.firstMatch(v);
  if (m == null) return null;
  int at(int i) => int.parse(m.group(i)!);
  final y = at(1), mo = at(2), d = at(3), h = at(4), mi = at(5);
  final s = m.group(6) == null ? 0 : at(6);
  if (mo < 1 || mo > 12 || d < 1 || h > 23 || mi > 59 || s > 59) return null;
  final frac = m.group(7);
  final micros = frac == null
      ? 0
      : int.parse(frac.padRight(6, '0').substring(0, 6));
  final local = DateTime.utc(y, mo, d, h, mi, s, 0, micros);
  if (local.month != mo || local.day != d) return null;
  if (m.group(8) == 'Z') return local;
  final oh = at(10), om = at(11);
  if (oh > 23 || om > 59) return null;
  final offset = Duration(hours: oh, minutes: om);
  return m.group(9) == '+' ? local.subtract(offset) : local.add(offset);
}

UsageWindow? _window(String key, Object? raw) {
  if (raw is! Map<String, dynamic>) return null;
  final status = raw['status'];
  final percent = raw['percent'];
  final reset = _strictTime(raw['resetsAt']);
  if (status != 'ok' && status != 'rate-limited') return null;
  if (percent is! num || !percent.isFinite || reset == null) return null;
  final (id, label, duration) = _windows[key]!;
  return UsageWindow(
    id: id,
    label: label,
    duration: duration,
    // Used up: full, whatever the number says.
    usedPercent: status == 'rate-limited' ? 100 : percent.toDouble(),
    resetAt: reset,
  );
}

/// The windows of a usage answer: only `usage.{rolling,weekly,monthly}`
/// with `status`, `percent` and `resetsAt`, each checked; a window that
/// is missing or unreadable is left out. Null when none is readable or
/// the body is not such an answer. Nothing else of the body is kept.
List<UsageWindow>? parseOpenCodeGoUsage(String body) {
  if (body.length > _maxBody) return null;
  final Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (json is! Map<String, dynamic>) return null;
  final usage = json['usage'];
  if (usage is! Map<String, dynamic>) return null;
  final windows = [for (final key in _windows.keys) ?_window(key, usage[key])];
  return windows.isEmpty ? null : windows;
}

/// The result of checking a key once (the settings dialog).
enum OpenCodeGoCheck { connected, rejected, notSubscribed, failed }

Map<String, String> _headers(String key, String userAgent) => {
  'Authorization': 'Bearer $key',
  'Accept': 'application/json',
  'User-Agent': userAgent,
};

/// One answer of the usage endpoint: its status (null: no answer, then
/// [failure] says why), the windows of a readable 200 and a 429's
/// Retry-After. Never the body or the key.
typedef _Answer = ({
  int? status,
  List<UsageWindow>? windows,
  HttpFailure? failure,
  Duration? retryAfter,
});

const _noAnswer = (
  status: null,
  windows: null,
  failure: HttpFailure.network,
  retryAfter: null,
);

/// A key's identity in memory: its SHA-256, never the key itself.
String _digestOf(String key) => sha256.convert(utf8.encode(key)).toString();

/// Why a key is not asked for a while.
class _Wait {
  _Wait(this.status, this.message, this.until);
  final SnapshotStatus status;
  final String message;
  final DateTime until;
}

/// One request under way for one key. Whoever waits for it ([join]) can
/// leave on their own (their cancel); the request is aborted only when the
/// last one has left. [owner]: the consent ticket of the poll that started
/// it (null for a check); a poll never joins a request whose grant has
/// ended.
class _Request {
  _Request(this.digest, this.owner);

  final String digest;
  final ConsentTicket? owner;
  final abort = Completer<void>();
  late final Future<_Answer> answer;
  int _waiting = 0;

  bool get joinable => !abort.isCompleted && (owner == null || owner!.valid);

  /// The answer, or null when [cancel] completes first.
  Future<_Answer?> join(Future<void>? cancel) {
    _waiting++;
    final out = Completer<_Answer?>();
    void leave(_Answer? a) {
      if (out.isCompleted) return;
      _waiting--;
      if (a == null && _waiting == 0 && !abort.isCompleted) abort.complete();
      out.complete(a);
    }

    answer.then(leave);
    cancel?.then((_) => leave(null));
    return out.future;
  }
}

/// OpenCode Go usage limits (5시간, 주간, 월간) from the documented usage
/// endpoint, with the user's own key.
///
/// Works only while [consent] is granted (the provider is on). A grant
/// that has been withdrawn (even if granted again: the key was replaced
/// or deleted) stops: nothing is sent, a request in flight is aborted and
/// its answer dropped.
///
/// After a 401 a key is not used for 30 minutes, after a 403 for 60, by
/// the polls and by [check] alike; each key has its own wait, so checking
/// another key never lifts or replaces it. Keys are known by their SHA-256
/// only, in memory.
///
/// [check] (the key dialog) shares this state: a request for the same key
/// already under way is joined rather than repeated, its refusal starts
/// the key's wait, and a working key's answer is the next poll's snapshot
/// (within two minutes), so saving a key costs one request. A check that
/// is cancelled changes nothing shared.
class OpenCodeGoCollector implements UsageCollector {
  OpenCodeGoCollector({
    required this.client,
    required this.keys,
    required this.consent,
    required this.userAgent,
    DateTime Function()? clock,
    this.httpTimeout = _httpTimeout,
  }) : _clock = clock ?? DateTime.now;

  final http.Client client;
  final OpenCodeGoKeySource keys;
  final ConsentGate consent;

  /// `tokenmori/<version>`, as the docs ask clients to identify themselves.
  final String userAgent;
  final Duration httpTimeout;
  final DateTime Function() _clock;

  /// Refused keys (by digest) and until when they are not asked.
  final Map<String, _Wait> _waits = {};

  /// Requests under way, by key digest; shared by [check] and [collect].
  final Map<String, _Request> _requests = {};

  /// The windows a successful [check] got, for the next [collect].
  ({String digest, List<UsageWindow> windows, DateTime at})? _checked;

  /// The wait of [digest] at [now], dropping waits that are over.
  _Wait? _waitFor(String digest, DateTime now) {
    _waits.removeWhere((_, w) => !now.isBefore(w.until));
    return _waits[digest];
  }

  @override
  ProviderId get id => ProviderId.opencodeGo;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    final now = _clock().toUtc();
    ProviderSnapshot fail(
      SnapshotStatus s,
      String m, {
      FailureReason failure = FailureReason.unknown,
      Duration? retryAfter,
      int? httpStatus,
    }) => staleFrom(
      id,
      previous,
      s,
      m,
      now,
      failure: failure,
      retryAfter: retryAfter,
      httpStatus: httpStatus,
    );
    final ticket = consent.take();
    if (ticket == null) {
      return fail(SnapshotStatus.needsLogin, openCodeGoOffMessage);
    }
    String? key;
    try {
      final bool unreadable;
      try {
        final found = await keys.lookupKey(proceed: () => ticket.valid);
        key = found.key;
        unreadable = found.unreadable;
      } on Object {
        return fail(SnapshotStatus.stale, openCodeGoRetryMessage);
      }
      if (!ticket.valid) {
        return fail(SnapshotStatus.needsLogin, openCodeGoOffMessage);
      }
      if (key == null) {
        return fail(
          SnapshotStatus.needsLogin,
          unreadable ? openCodeGoReenterMessage : openCodeGoNoKeyMessage,
        );
      }
      final digest = _digestOf(key);
      final wait = _waitFor(digest, now);
      if (wait != null) return fail(wait.status, wait.message);
      final checked = _checked;
      _checked = null;
      if (checked != null &&
          checked.digest == digest &&
          !now.isBefore(checked.at) &&
          now.difference(checked.at) < _checkFreshFor) {
        return ProviderSnapshot(
          provider: id,
          windows: checked.windows,
          fetchedAt: checked.at,
          status: SnapshotStatus.ok,
        );
      }
      return await _ask(key, digest, ticket, now, fail);
    } finally {
      key = null;
    }
  }

  /// Checks [key] once for the key dialog: whether it works. Never
  /// throws. A key that waits after a refusal gets that verdict without a
  /// request. When [cancel] completes first: failed, and nothing is
  /// recorded.
  Future<OpenCodeGoCheck> check(String key, {Future<void>? cancel}) async {
    final now = _clock().toUtc();
    final digest = _digestOf(key);
    final wait = _waitFor(digest, now);
    if (wait != null) {
      return wait.status == SnapshotStatus.rejected
          ? OpenCodeGoCheck.rejected
          : OpenCodeGoCheck.notSubscribed;
    }
    final answer = await _request(key, digest, null).join(cancel);
    if (answer == null) return OpenCodeGoCheck.failed;
    switch (answer.status) {
      case 200 when answer.windows != null:
        _checked = (digest: digest, windows: answer.windows!, at: now);
        return OpenCodeGoCheck.connected;
      case 401:
        _refused(digest, 401, now);
        return OpenCodeGoCheck.rejected;
      case 403:
        _refused(digest, 403, now);
        return OpenCodeGoCheck.notSubscribed;
      default:
        return OpenCodeGoCheck.failed;
    }
  }

  void _refused(String digest, int status, DateTime now) {
    _waits[digest] = status == 401
        ? _Wait(
            SnapshotStatus.rejected,
            openCodeGoRejectedMessage,
            now.add(_rejectedWait),
          )
        : _Wait(
            SnapshotStatus.needsLogin,
            openCodeGoNotSubscribedMessage,
            now.add(_notSubscribedWait),
          );
  }

  /// The request under way for [digest] that may be joined, or a new one.
  _Request _request(String key, String digest, ConsentTicket? owner) {
    final running = _requests[digest];
    if (running != null && running.joinable) return running;
    final r = _Request(digest, owner);
    r.answer = _send(key, r.abort.future);
    _requests[digest] = r;
    r.answer.whenComplete(() {
      if (identical(_requests[digest], r)) _requests.remove(digest);
    }).ignore();
    return r;
  }

  Future<_Answer> _send(String key, Future<void>? cancel) async {
    try {
      final res = await boundedGet(
        client,
        Uri.parse(openCodeGoUsageUrl),
        _headers(key, userAgent),
        httpTimeout,
        cancel: cancel,
        maxBytes: _maxBody,
      );
      return (
        status: res.statusCode,
        windows: res.statusCode == 200 && res.body != null
            ? parseOpenCodeGoUsage(res.body!)
            : null,
        failure: res.failure,
        retryAfter: res.retryAfter,
      );
    } on Object {
      // Never throw, never pass on an error text (it could hold the key).
      return _noAnswer;
    }
  }

  Future<ProviderSnapshot> _ask(
    String key,
    String digest,
    ConsentTicket ticket,
    DateTime now,
    ProviderSnapshot Function(
      SnapshotStatus,
      String, {
      FailureReason failure,
      Duration? retryAfter,
      int? httpStatus,
    })
    fail,
  ) async {
    final answer =
        await _request(key, digest, ticket).join(ticket.withdrawn) ?? _noAnswer;
    if (!ticket.valid) {
      return fail(SnapshotStatus.needsLogin, openCodeGoOffMessage);
    }
    switch (answer.status) {
      case 200:
        final windows = answer.windows;
        if (windows == null) {
          return fail(
            SnapshotStatus.error,
            openCodeGoUnreadableMessage,
            failure: FailureReason.badResponse,
            httpStatus: 200,
          );
        }
        return ProviderSnapshot(
          provider: id,
          windows: windows,
          fetchedAt: now,
          status: SnapshotStatus.ok,
        );
      case 401 || 403:
        _refused(digest, answer.status!, now);
        final wait = _waits[digest]!;
        return fail(wait.status, wait.message);
      default:
        // The same handling as the other services: a 429 waits for its
        // Retry-After and blocks manual refreshes meanwhile.
        return fail(
          SnapshotStatus.stale,
          openCodeGoRetryMessage,
          failure: failureOfHttp(answer.status, answer.failure),
          retryAfter: answer.retryAfter,
          httpStatus: answer.status,
        );
    }
  }
}
