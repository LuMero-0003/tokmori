import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models.dart';
import 'collector.dart';
import 'config_scan.dart';
import 'consent_gate.dart';
import 'http_get.dart';

/// The only URL a DeepSeek key is ever sent to (official API docs,
/// GET /user/balance, bearer auth). Never taken from a config file.
const deepSeekBalanceUrl = 'https://api.deepseek.com/user/balance';
const _deepSeekHost = 'api.deepseek.com';
const _httpTimeout = Duration(seconds: 15);

/// Where the key is looked for, for the "키를 찾지 못했어요" hint.
const deepSeekKeyPlaces = 'Claude Code·Codex 설정, DEEPSEEK_API_KEY';

const _msgNoKey = '키를 찾지 못했어요 · $deepSeekKeyPlaces';

/// The message when a config file exists but was declined by the strict
/// scanner (see the design doc's accepted subset); says nothing of its
/// contents.
const deepSeekDeclinedMessage = '설정 파일이 복잡해 키를 읽지 않았어요';

/// What to do then.
const deepSeekDeclinedHelp = 'DEEPSEEK_API_KEY 환경변수를 쓰면 돼요';
const _msgNoConsent = '연결에 동의가 필요해요';
const _msgRejected = '키가 거절됐어요';
const _msgRetry = '잠시 후 다시 시도해요';
const _msgUnreadable = '사용량을 못 읽었어요';

/// `https://` (any case), a host of letters and dots, optionally `:443`,
/// optionally a plain path. Checked on the raw text, so no URI parser
/// normalises anything first (`0x1bb`, `+443`, `%61pi`, `@`, `\`, a query
/// or fragment all decline) and nothing can throw.
final _deepSeekUrl = RegExp(
  r'^[Hh][Tt][Tt][Pp][Ss]://([A-Za-z.]+)(?::443)?(?:/[A-Za-z0-9._~/-]*)?$',
);

/// Whether [v] is an https URL of `api.deepseek.com` (see [_deepSeekUrl]).
bool _isDeepSeekUrl(String? v) {
  if (v == null) return false;
  final m = _deepSeekUrl.firstMatch(v.trim());
  return m != null && m[1]!.toLowerCase() == _deepSeekHost;
}

/// What [DeepSeekKeySource.hasHint] found.
enum DeepSeekHint {
  /// A DeepSeek setup exists.
  found,

  /// None found, but a config file was declined by the strict scanner.
  declined,

  /// Nothing.
  none,
}

const _claudeBase = ['env', 'ANTHROPIC_BASE_URL'];
const _claudeToken = ['env', 'ANTHROPIC_AUTH_TOKEN'];
const _claudeApiKey = ['env', 'ANTHROPIC_API_KEY'];
const _codexBase = ['model_providers', 'deepseek', 'base_url'];
const _codexToken = [
  'model_providers',
  'deepseek',
  'experimental_bearer_token',
];

/// Finds a DeepSeek API key that the user's tools already store. Reads
/// only; never writes, caches or logs anything.
///
/// Order: `~/.claude/settings.json` `env` (only with a DeepSeek
/// `ANTHROPIC_BASE_URL`), `~/.codex/config.toml`
/// `[model_providers.deepseek]` (only with a DeepSeek `base_url`), then the
/// environment (`DEEPSEEK_API_KEY`, or `ANTHROPIC_AUTH_TOKEN` /
/// `ANTHROPIC_API_KEY` with a DeepSeek `ANTHROPIC_BASE_URL`).
///
/// Files are read as bytes (at most [maxConfigBytes]) and scanned with
/// [scanJsonStrings] / [scanTomlStrings]; a file they do not fully
/// understand gives no key.
class DeepSeekKeySource {
  DeepSeekKeySource({
    required this.homeDir,
    bool Function(String name)? hasVariable,
    String? Function(String name)? readVariable,
  }) : _hasVariable = hasVariable ?? Platform.environment.containsKey,
       _readVariable = readVariable ?? ((n) => Platform.environment[n]);

  final String homeDir;
  final bool Function(String name) _hasVariable;
  final String? Function(String name) _readVariable;

  String get _claudeSettings => p.join(homeDir, '.claude', 'settings.json');
  String get _codexConfig => p.join(homeDir, '.codex', 'config.toml');

  /// Whether a DeepSeek setup exists, without taking any key. Decoded into
  /// strings: only the base URLs (Claude Code `env.ANTHROPIC_BASE_URL`,
  /// Codex `model_providers.deepseek.base_url`, the `ANTHROPIC_BASE_URL`
  /// variable) and the object keys on the way to them. Every other string
  /// in the files, tokens included, is skipped without being decoded; the
  /// file bytes are dropped when this returns. For `DEEPSEEK_API_KEY` only
  /// the variable's presence is checked. [DeepSeekHint.declined] when
  /// nothing was found but a file was declined.
  Future<DeepSeekHint> hasHint() async {
    var declined = false;
    final claude = await readCappedBytes(_claudeSettings);
    if (claude != null) {
      final v = scanJsonStrings(claude, const [_claudeBase]);
      if (v == null) declined = true;
      if (_isDeepSeekUrl(v?.first)) return DeepSeekHint.found;
    }
    final codex = await readCappedBytes(_codexConfig);
    if (codex != null) {
      final v = scanTomlStrings(codex, const [_codexBase]);
      if (v == null) declined = true;
      if (_isDeepSeekUrl(v?.first)) return DeepSeekHint.found;
    }
    if (_hasVariable('DEEPSEEK_API_KEY') ||
        _isDeepSeekUrl(_readVariable('ANTHROPIC_BASE_URL'))) {
      return DeepSeekHint.found;
    }
    return declined ? DeepSeekHint.declined : DeepSeekHint.none;
  }

  /// The key, or null when none is configured for DeepSeek (or [proceed]
  /// turned false). The caller keeps it only for the request it makes.
  Future<String?> readKey({bool Function()? proceed}) async =>
      (await lookupKey(proceed: proceed)).key;

  /// [readKey], and whether a config file was declined on the way (see
  /// [deepSeekDeclinedMessage]). [proceed] is asked before each place is
  /// looked at and between the steps of each file read: once it says no,
  /// nothing more is read.
  Future<({String? key, bool declined})> lookupKey({
    bool Function()? proceed,
  }) async {
    final go = proceed ?? () => true;
    var declined = false;
    if (!go()) return (key: null, declined: false);
    final claude = await readCappedBytes(_claudeSettings, proceed: go);
    if (claude != null && go()) {
      final v = scanJsonStrings(claude, const [
        _claudeBase,
        _claudeToken,
        _claudeApiKey,
      ]);
      if (v == null) {
        declined = true;
      } else if (_isDeepSeekUrl(v[0])) {
        final key = _nonEmpty(v[1]) ?? _nonEmpty(v[2]);
        if (key != null) return (key: key, declined: false);
      }
    }
    if (!go()) return (key: null, declined: false);
    final codex = await readCappedBytes(_codexConfig, proceed: go);
    if (codex != null && go()) {
      final v = scanTomlStrings(codex, const [_codexBase, _codexToken]);
      if (v == null) {
        declined = true;
      } else if (_isDeepSeekUrl(v[0])) {
        final key = _nonEmpty(v[1]);
        if (key != null) return (key: key, declined: false);
      }
    }
    if (!go()) return (key: null, declined: false);
    return (key: _fromEnv(), declined: declined);
  }

  String? _fromEnv() {
    final direct = _nonEmpty(_readVariable('DEEPSEEK_API_KEY'));
    if (direct != null) return direct;
    if (!_isDeepSeekUrl(_readVariable('ANTHROPIC_BASE_URL'))) return null;
    return _nonEmpty(_readVariable('ANTHROPIC_AUTH_TOKEN')) ??
        _nonEmpty(_readVariable('ANTHROPIC_API_KEY'));
  }
}

String? _nonEmpty(String? v) =>
    v != null && v.trim().isNotEmpty ? v.trim() : null;

String? _amount(Object? v) => isBalanceAmount(v) ? v as String : null;

/// GET /user/balance: `is_available` (bool) and `balance_infos` (each
/// `currency`, `total_balance`, `granted_balance`, `topped_up_balance`).
/// Only these fields are taken, each checked: the currency must be one of
/// the documented codes ([BalanceCurrency]) and amounts decimal strings
/// ([isBalanceAmount]); an entry failing any check is dropped, nothing
/// else of the body is kept. Null when the shape itself is not the
/// documented one: also more entries than currencies, or one currency
/// twice.
({bool available, List<Balance> balances})? parseDeepSeekBalance(String body) {
  Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (json is! Map<String, dynamic>) return null;
  final available = json['is_available'];
  final infos = json['balance_infos'];
  if (available is! bool ||
      infos is! List ||
      infos.length > BalanceCurrency.values.length) {
    return null;
  }
  // One currency twice is refused, even when one of the entries is bad.
  final seen = <BalanceCurrency>{};
  for (final e in infos) {
    if (e is! Map) continue;
    final c = BalanceCurrency.fromCode(e['currency']);
    if (c != null && !seen.add(c)) return null;
  }
  final balances = [
    for (final e in infos)
      if (e is Map<String, dynamic>)
        if ((
              BalanceCurrency.fromCode(e['currency']),
              _amount(e['total_balance']),
              _amount(e['granted_balance']),
              _amount(e['topped_up_balance']),
            )
            case (
              final BalanceCurrency c,
              final String t,
              final String g,
              final String u,
            ))
          Balance(currency: c, total: t, granted: g, toppedUp: u),
  ];
  return (available: available, balances: balances);
}

/// DeepSeek's prepaid balance. Reads a key only under a grant of
/// [consent] (DeepSeek on and agreed to), for one request, and sends it
/// only to [deepSeekBalanceUrl]. Work begun under a grant that has since
/// been withdrawn (even if granted again) stops: no further place is
/// read, nothing is sent, a request in flight is aborted and its answer
/// dropped.
class DeepSeekCollector implements UsageCollector {
  DeepSeekCollector({
    required this.client,
    required this.keys,
    required this.consent,
    DateTime Function()? clock,
    this.httpTimeout = _httpTimeout,
  }) : _clock = clock ?? DateTime.now;

  final http.Client client;
  final DeepSeekKeySource keys;
  final ConsentGate consent;
  final Duration httpTimeout;
  final DateTime Function() _clock;

  @override
  ProviderId get id => ProviderId.deepseek;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    final now = _clock().toUtc();
    ProviderSnapshot fail(SnapshotStatus s, String m) =>
        staleFrom(id, previous, s, m, now);
    final ticket = consent.take();
    if (ticket == null) return fail(SnapshotStatus.needsLogin, _msgNoConsent);
    String? key;
    var declined = false;
    try {
      try {
        final found = await keys.lookupKey(proceed: () => ticket.valid);
        key = found.key;
        declined = found.declined;
      } on Object {
        // Never throw, never pass on an error text (it could hold anything).
        return fail(SnapshotStatus.stale, _msgRetry);
      }
      // Turned off while the files were read: the key is not used.
      if (!ticket.valid) {
        return fail(SnapshotStatus.needsLogin, _msgNoConsent);
      }
      if (key == null) {
        return fail(
          SnapshotStatus.needsLogin,
          declined ? deepSeekDeclinedMessage : _msgNoKey,
        );
      }
      final out = await _ask(key, ticket, previous, now, fail);
      // Second layer: no amount the app could show (this answer's or a
      // kept older one, rounded as shown) may carry part of the key.
      if (_carriesKey(out, key)) {
        return ProviderSnapshot(
          provider: id,
          windows: const [],
          fetchedAt: now,
          status: SnapshotStatus.error,
          message: _msgUnreadable,
        );
      }
      return out;
    } finally {
      key = null;
    }
  }

  Future<ProviderSnapshot> _ask(
    String key,
    ConsentTicket ticket,
    ProviderSnapshot? previous,
    DateTime now,
    ProviderSnapshot Function(SnapshotStatus, String) fail,
  ) async {
    try {
      final res = await boundedGet(
        client,
        Uri.parse(deepSeekBalanceUrl),
        {'Authorization': 'Bearer $key', 'Accept': 'application/json'},
        httpTimeout,
        cancel: ticket.withdrawn,
      );
      // Withdrawn while asking: the answer is dropped.
      if (!ticket.valid) {
        return fail(SnapshotStatus.needsLogin, _msgNoConsent);
      }
      switch (res.statusCode) {
        case 200:
          final parsed = res.body == null
              ? null
              : parseDeepSeekBalance(res.body!);
          if (parsed == null || parsed.available && parsed.balances.isEmpty) {
            return fail(
              SnapshotStatus.error,
              _msgUnreadable,
            ).copyWith(failure: FailureReason.badResponse);
          }
          return ProviderSnapshot(
            provider: id,
            windows: const [],
            fetchedAt: now,
            status: SnapshotStatus.ok,
            balances: parsed.balances.isEmpty
                ? (previous?.balances ?? const [])
                : parsed.balances,
            balanceAvailable: parsed.available,
          );
        case 401:
          return fail(
            SnapshotStatus.rejected,
            _msgRejected,
          ).copyWith(failure: FailureReason.auth);
        case 402:
          return ProviderSnapshot(
            provider: id,
            windows: const [],
            fetchedAt: now,
            status: SnapshotStatus.ok,
            balances: previous?.balances ?? const [],
            balanceAvailable: false,
          );
        default:
          final failure = failureOfHttp(res.statusCode, res.failure);
          return fail(SnapshotStatus.stale, _msgRetry).copyWith(
            failure: failure,
            httpStatus: res.statusCode,
            retryAfter: failure == FailureReason.rateLimited
                ? res.retryAfter
                : null,
          );
      }
    } on Object {
      // Never throw, never pass on an error text (it could hold anything).
      return fail(SnapshotStatus.stale, _msgRetry);
    }
  }
}

/// Whether an amount of [s], as given or as the app shows it
/// ([balanceDisplayTexts]: currency sign, rounding and parts included),
/// contains 8 characters of [key] in a row (all of it when shorter). Only
/// these response-derived values are checked: fixed texts (provider names,
/// field names, messages) are the app's own and would only hide good
/// balances (a key holding "deepseek").
bool _carriesKey(ProviderSnapshot s, String key) {
  final part = key.length < 8 ? key.length : 8;
  if (part == 0) return false;
  final shown = <String>{
    for (final b in s.balances) ...[
      b.total,
      b.granted,
      b.toppedUp,
      ...balanceDisplayTexts(b),
    ],
  };
  for (var i = 0; i + part <= key.length; i++) {
    final piece = key.substring(i, i + part);
    if (shown.any((a) => a.contains(piece))) return true;
  }
  return false;
}
