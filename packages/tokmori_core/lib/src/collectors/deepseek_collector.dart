import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models.dart';
import 'collector.dart';
import 'config_scan.dart';
import 'http_get.dart';

/// The only URL a DeepSeek key is ever sent to (official API docs,
/// GET /user/balance, bearer auth). Never taken from a config file.
const deepSeekBalanceUrl = 'https://api.deepseek.com/user/balance';
const _deepSeekHost = 'api.deepseek.com';
const _httpTimeout = Duration(seconds: 15);

/// Where the key is looked for, for the "키를 찾지 못했어요" hint.
const deepSeekKeyPlaces = 'Claude Code·Codex 설정, DEEPSEEK_API_KEY';

const _msgNoKey = '키를 찾지 못했어요 · $deepSeekKeyPlaces';
const _msgNoConsent = '연결에 동의가 필요해요';
const _msgRejected = '키가 거절됐어요';
const _msgRetry = '잠시 후 다시 시도해요';
const _msgUnreadable = '사용량을 못 읽었어요';

bool _isDeepSeekUrl(String? v) {
  if (v == null) return false;
  final u = Uri.tryParse(v.trim());
  return u != null &&
      u.scheme == 'https' &&
      u.host.toLowerCase() == _deepSeekHost;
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
  /// the variable's presence is checked.
  Future<bool> hasHint() async {
    final claude = await readCappedBytes(_claudeSettings);
    if (claude != null &&
        _isDeepSeekUrl(scanJsonStrings(claude, const [_claudeBase])?.first)) {
      return true;
    }
    final codex = await readCappedBytes(_codexConfig);
    if (codex != null &&
        _isDeepSeekUrl(scanTomlStrings(codex, const [_codexBase])?.first)) {
      return true;
    }
    return _hasVariable('DEEPSEEK_API_KEY') ||
        _isDeepSeekUrl(_readVariable('ANTHROPIC_BASE_URL'));
  }

  /// The key, or null when none is configured for DeepSeek. The caller
  /// keeps it only for the request it makes.
  Future<String?> readKey() async =>
      await _fromClaude() ?? await _fromCodex() ?? _fromEnv();

  Future<String?> _fromClaude() async {
    final bytes = await readCappedBytes(_claudeSettings);
    if (bytes == null) return null;
    final v = scanJsonStrings(bytes, const [
      _claudeBase,
      _claudeToken,
      _claudeApiKey,
    ]);
    if (v == null || !_isDeepSeekUrl(v[0])) return null;
    return _nonEmpty(v[1]) ?? _nonEmpty(v[2]);
  }

  Future<String?> _fromCodex() async {
    final bytes = await readCappedBytes(_codexConfig);
    if (bytes == null) return null;
    final v = scanTomlStrings(bytes, const [_codexBase, _codexToken]);
    if (v == null || !_isDeepSeekUrl(v[0])) return null;
    return _nonEmpty(v[1]);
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
/// ([isBalanceAmount]);
/// an entry failing any check is dropped, nothing else of the body is
/// kept. Null when the shape itself is not the documented one.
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
  if (available is! bool || infos is! List) return null;
  return (
    available: available,
    balances: [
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
    ],
  );
}

/// DeepSeek's prepaid balance. Reads a key only when [allowed] (enabled
/// and consented), for one request, and sends it only to
/// [deepSeekBalanceUrl].
class DeepSeekCollector implements UsageCollector {
  DeepSeekCollector({
    required this.client,
    required this.keys,
    required this.allowed,
    DateTime Function()? clock,
    this.httpTimeout = _httpTimeout,
  }) : _clock = clock ?? DateTime.now;

  final http.Client client;
  final DeepSeekKeySource keys;
  final bool Function() allowed;
  final Duration httpTimeout;
  final DateTime Function() _clock;

  @override
  ProviderId get id => ProviderId.deepseek;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    final now = _clock().toUtc();
    ProviderSnapshot fail(SnapshotStatus s, String m) =>
        staleFrom(id, previous, s, m, now);
    String? key;
    try {
      if (!allowed()) return fail(SnapshotStatus.needsLogin, _msgNoConsent);
      key = await keys.readKey();
      // Turned off while the files were read: the key is not used.
      if (!allowed()) return fail(SnapshotStatus.needsLogin, _msgNoConsent);
      if (key == null) return fail(SnapshotStatus.needsLogin, _msgNoKey);
      final res = await boundedGet(client, Uri.parse(deepSeekBalanceUrl), {
        'Authorization': 'Bearer $key',
        'Accept': 'application/json',
      }, httpTimeout);
      final ProviderSnapshot out;
      switch (res.statusCode) {
        case 200:
          final parsed = res.body == null
              ? null
              : parseDeepSeekBalance(res.body!);
          if (parsed == null || parsed.available && parsed.balances.isEmpty) {
            return fail(SnapshotStatus.error, _msgUnreadable);
          }
          out = ProviderSnapshot(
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
          return fail(SnapshotStatus.rejected, _msgRejected);
        case 402:
          out = ProviderSnapshot(
            provider: id,
            windows: const [],
            fetchedAt: now,
            status: SnapshotStatus.ok,
            balances: previous?.balances ?? const [],
            balanceAvailable: false,
          );
        default:
          return fail(SnapshotStatus.stale, _msgRetry);
      }
      // Second layer: nothing from the response may carry the key on.
      if (_carriesKey(out, key)) {
        return fail(SnapshotStatus.error, _msgUnreadable);
      }
      return out;
    } on Object {
      // Never throw, never pass on an error text (it could hold anything).
      return fail(SnapshotStatus.stale, _msgRetry);
    } finally {
      key = null;
    }
  }
}

/// Whether [s] would show any part of [key] (8 characters or more of it).
bool _carriesKey(ProviderSnapshot s, String key) {
  final text = '$s ${jsonEncode(s.toJson())}';
  if (text.contains(key)) return true;
  const part = 8;
  for (var i = 0; i + part <= key.length; i++) {
    if (text.contains(key.substring(i, i + part))) return true;
  }
  return false;
}
