import 'dart:convert';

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

/// One answer of the usage endpoint: its status (null: no answer) and the
/// windows of a readable 200. Never the body or the key.
typedef _Answer = ({int? status, List<UsageWindow>? windows});

/// OpenCode Go usage limits (5시간, 주간, 월간) from the documented usage
/// endpoint, with the user's own key.
///
/// Works only while [consent] is granted (the provider is on). A grant
/// that has been withdrawn (even if granted again: the key was replaced
/// or deleted) stops: nothing is sent, a request in flight is aborted and
/// its answer dropped.
///
/// After a 401 the same key is not used for 30 minutes, after a 403 for
/// 60; a different key asks at once. Only the key's hash is remembered,
/// in memory.
///
/// [check] (the key dialog) shares this state: a request for the same key
/// already under way is joined rather than repeated, its refusal starts
/// the same wait, and a working key's answer is the next poll's snapshot
/// (within two minutes), so saving a key costs one request.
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

  /// The last refused key (hash only), why, and until when.
  ({int hash, SnapshotStatus status, String message, DateTime until})? _wait;

  /// The request under way (by key hash), shared by [check] and [collect].
  ({int hash, Future<_Answer> answer})? _asking;

  /// The windows a successful [check] got, for the next [collect].
  ({int hash, List<UsageWindow> windows, DateTime at})? _checked;

  @override
  ProviderId get id => ProviderId.opencodeGo;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    final now = _clock().toUtc();
    ProviderSnapshot fail(SnapshotStatus s, String m) =>
        staleFrom(id, previous, s, m, now);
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
      final wait = _wait;
      if (wait != null &&
          wait.hash == key.hashCode &&
          now.isBefore(wait.until)) {
        return fail(wait.status, wait.message);
      }
      _wait = null;
      final checked = _checked;
      _checked = null;
      if (checked != null &&
          checked.hash == key.hashCode &&
          !now.isBefore(checked.at) &&
          now.difference(checked.at) < _checkFreshFor) {
        return ProviderSnapshot(
          provider: id,
          windows: checked.windows,
          fetchedAt: checked.at,
          status: SnapshotStatus.ok,
        );
      }
      return await _ask(key, ticket, now, fail);
    } finally {
      key = null;
    }
  }

  /// Checks [key] once for the key dialog: whether it works. Never
  /// throws. Asks even while the same key waits after a refusal (the user
  /// asked), and records a refusal for the polls.
  Future<OpenCodeGoCheck> check(String key, {Future<void>? cancel}) async {
    final now = _clock().toUtc();
    final hash = key.hashCode;
    final answer = await _request(key, cancel);
    switch (answer.status) {
      case 200 when answer.windows != null:
        _wait = null;
        _checked = (hash: hash, windows: answer.windows!, at: now);
        return OpenCodeGoCheck.connected;
      case 401:
        _refused(hash, 401, now);
        return OpenCodeGoCheck.rejected;
      case 403:
        _refused(hash, 403, now);
        return OpenCodeGoCheck.notSubscribed;
      default:
        return OpenCodeGoCheck.failed;
    }
  }

  void _refused(int hash, int status, DateTime now) {
    _wait = status == 401
        ? (
            hash: hash,
            status: SnapshotStatus.rejected,
            message: openCodeGoRejectedMessage,
            until: now.add(_rejectedWait),
          )
        : (
            hash: hash,
            status: SnapshotStatus.needsLogin,
            message: openCodeGoNotSubscribedMessage,
            until: now.add(_notSubscribedWait),
          );
  }

  /// One request with [key], or the one already under way for it.
  Future<_Answer> _request(String key, Future<void>? cancel) {
    final hash = key.hashCode;
    final asking = _asking;
    if (asking != null && asking.hash == hash) return asking.answer;
    final answer = _send(key, cancel);
    final entry = (hash: hash, answer: answer);
    _asking = entry;
    answer.whenComplete(() {
      if (identical(_asking, entry)) _asking = null;
    }).ignore();
    return answer;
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
      );
    } on Object {
      // Never throw, never pass on an error text (it could hold the key).
      return (status: null, windows: null);
    }
  }

  Future<ProviderSnapshot> _ask(
    String key,
    ConsentTicket ticket,
    DateTime now,
    ProviderSnapshot Function(SnapshotStatus, String) fail,
  ) async {
    final answer = await _request(key, ticket.withdrawn);
    if (!ticket.valid) {
      return fail(SnapshotStatus.needsLogin, openCodeGoOffMessage);
    }
    switch (answer.status) {
      case 200:
        final windows = answer.windows;
        if (windows == null) {
          return fail(SnapshotStatus.error, openCodeGoUnreadableMessage);
        }
        return ProviderSnapshot(
          provider: id,
          windows: windows,
          fetchedAt: now,
          status: SnapshotStatus.ok,
        );
      case 401 || 403:
        _refused(key.hashCode, answer.status!, now);
        final wait = _wait!;
        return fail(wait.status, wait.message);
      default:
        return fail(SnapshotStatus.stale, openCodeGoRetryMessage);
    }
  }
}
