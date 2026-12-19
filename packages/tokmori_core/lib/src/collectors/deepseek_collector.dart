import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models.dart';
import 'collector.dart';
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

bool _isDeepSeekUrl(Object? v) {
  if (v is! String) return false;
  final u = Uri.tryParse(v.trim());
  return u != null &&
      u.scheme == 'https' &&
      u.host.toLowerCase() == _deepSeekHost;
}

/// Finds a DeepSeek API key that the user's tools already store. Reads
/// only; never writes, caches or logs anything.
///
/// Order: `~/.claude/settings.json` `env` (only with a DeepSeek
/// `ANTHROPIC_BASE_URL`), `~/.codex/config.toml`
/// `[model_providers.deepseek]` (only with a DeepSeek `base_url`), then the
/// environment (`DEEPSEEK_API_KEY`, or `ANTHROPIC_AUTH_TOKEN` /
/// `ANTHROPIC_API_KEY` with a DeepSeek `ANTHROPIC_BASE_URL`).
class DeepSeekKeySource {
  DeepSeekKeySource({required this.homeDir, Map<String, String>? environment})
    : _env = environment ?? Platform.environment;

  final String homeDir;
  final Map<String, String> _env;

  String get _claudeSettings => p.join(homeDir, '.claude', 'settings.json');
  String get _codexConfig => p.join(homeDir, '.codex', 'config.toml');

  /// Whether a DeepSeek setup exists, without taking any key: only the
  /// base URL in Claude Code's `env`, the presence of the Codex table
  /// header, and the environment variable names are looked at.
  bool hasHint() {
    final env = _claudeEnv();
    if (env != null && _isDeepSeekUrl(env['ANTHROPIC_BASE_URL'])) return true;
    final toml = _readText(_codexConfig);
    if (toml != null &&
        const LineSplitter()
            .convert(toml)
            .any((l) => _tableName(l) == 'model_providers.deepseek')) {
      return true;
    }
    return _env.containsKey('DEEPSEEK_API_KEY') ||
        _isDeepSeekUrl(_env['ANTHROPIC_BASE_URL']);
  }

  /// The key, or null when none is configured for DeepSeek. The caller
  /// keeps it only for the request it makes.
  String? readKey() => _fromClaude() ?? _fromCodex() ?? _fromEnv();

  String? _fromClaude() {
    final env = _claudeEnv();
    if (env == null || !_isDeepSeekUrl(env['ANTHROPIC_BASE_URL'])) return null;
    return _nonEmpty(env['ANTHROPIC_AUTH_TOKEN']) ??
        _nonEmpty(env['ANTHROPIC_API_KEY']);
  }

  String? _fromCodex() {
    final toml = _readText(_codexConfig);
    if (toml == null) return null;
    final table = codexProviderTable(toml, 'deepseek');
    if (table == null || !_isDeepSeekUrl(table['base_url'])) return null;
    return _nonEmpty(table['experimental_bearer_token']);
  }

  String? _fromEnv() {
    final direct = _nonEmpty(_env['DEEPSEEK_API_KEY']);
    if (direct != null) return direct;
    if (!_isDeepSeekUrl(_env['ANTHROPIC_BASE_URL'])) return null;
    return _nonEmpty(_env['ANTHROPIC_AUTH_TOKEN']) ??
        _nonEmpty(_env['ANTHROPIC_API_KEY']);
  }

  Map<String, dynamic>? _claudeEnv() {
    final text = _readText(_claudeSettings);
    if (text == null) return null;
    try {
      final json = jsonDecode(text);
      final env = json is Map<String, dynamic> ? json['env'] : null;
      return env is Map<String, dynamic> ? env : null;
    } on FormatException {
      return null;
    }
  }
}

String? _nonEmpty(Object? v) =>
    v is String && v.trim().isNotEmpty ? v.trim() : null;

String? _readText(String path) {
  try {
    final f = File(path);
    return f.existsSync() ? f.readAsStringSync() : null;
  } on FileSystemException {
    return null;
  } on FormatException {
    // Not UTF-8.
    return null;
  }
}

/// `[a.b]` → "a.b"; null for any other line.
String? _tableName(String line) {
  final m = RegExp(r'^\s*\[\s*([A-Za-z0-9_.\-]+)\s*\]\s*(#.*)?$')
      .firstMatch(line);
  return m?.group(1);
}

/// The string keys of `[model_providers.<name>]` in a Codex
/// `config.toml`. Reads only that table and only single-line basic
/// (`"..."`, with escapes) and literal (`'...'`) strings; anything else
/// in it is skipped. Null when the table is missing.
Map<String, String>? codexProviderTable(String toml, String name) {
  Map<String, String>? out;
  var inside = false;
  for (final line in const LineSplitter().convert(toml)) {
    final t = line.trimLeft();
    if (t.startsWith('[')) {
      inside = _tableName(line) == 'model_providers.$name';
      if (inside) out ??= {};
      continue;
    }
    if (!inside) continue;
    final m = RegExp(r'^([A-Za-z0-9_\-]+)\s*=\s*(.*)$').firstMatch(t);
    if (m == null) continue;
    final value = _tomlString(m.group(2)!);
    if (value != null) out![m.group(1)!] = value;
  }
  return out;
}

String? _tomlString(String raw) {
  if (raw.startsWith("'")) {
    final end = raw.indexOf("'", 1);
    return end < 0 ? null : raw.substring(1, end);
  }
  if (!raw.startsWith('"') || raw.startsWith('"""')) return null;
  final b = StringBuffer();
  for (var i = 1; i < raw.length; i++) {
    final c = raw[i];
    if (c == '"') return b.toString();
    if (c != r'\') {
      b.write(c);
      continue;
    }
    if (++i >= raw.length) return null;
    switch (raw[i]) {
      case '"':
        b.write('"');
      case r'\':
        b.write(r'\');
      case 'n':
        b.write('\n');
      case 't':
        b.write('\t');
      case 'r':
        b.write('\r');
      case 'b':
        b.write('\b');
      case 'f':
        b.write('\f');
      case 'u' || 'U':
        final len = raw[i] == 'u' ? 4 : 8;
        if (i + len >= raw.length) return null;
        final code = int.tryParse(raw.substring(i + 1, i + 1 + len), radix: 16);
        if (code == null || code > 0x10FFFF) return null;
        b.writeCharCode(code);
        i += len;
      default:
        return null;
    }
  }
  return null;
}

final _decimal = RegExp(r'^-?\d+(\.\d+)?$');

String? _amount(Object? v) {
  if (v is String) return _decimal.hasMatch(v.trim()) ? v.trim() : null;
  if (v is num && v.isFinite) return v.toString();
  return null;
}

/// GET /user/balance: `is_available` (bool) and `balance_infos` (each
/// `currency`, `total_balance`, `granted_balance`, `topped_up_balance`).
/// Unknown fields are ignored and odd entries skipped; null when the shape
/// itself is not the documented one.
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
                e['currency'],
                _amount(e['total_balance']),
                _amount(e['granted_balance']),
                _amount(e['topped_up_balance']),
              )
              case (
                final String c,
                final String t,
                final String g,
                final String u,
              )
              when c.trim().isNotEmpty)
            Balance(currency: c.trim(), total: t, granted: g, toppedUp: u),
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
    try {
      if (!allowed()) return fail(SnapshotStatus.needsLogin, _msgNoConsent);
      final HttpGetResult res;
      {
        final key = keys.readKey();
        if (key == null) return fail(SnapshotStatus.needsLogin, _msgNoKey);
        res = await boundedGet(client, Uri.parse(deepSeekBalanceUrl), {
          'Authorization': 'Bearer $key',
          'Accept': 'application/json',
        }, httpTimeout);
      }
      switch (res.statusCode) {
        case 200:
          final parsed = res.body == null
              ? null
              : parseDeepSeekBalance(res.body!);
          if (parsed == null || parsed.available && parsed.balances.isEmpty) {
            return fail(SnapshotStatus.error, _msgUnreadable);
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
          return fail(SnapshotStatus.rejected, _msgRejected);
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
          return fail(SnapshotStatus.stale, _msgRetry);
      }
    } on Object {
      // Never throw, never pass on an error text (it could hold anything).
      return fail(SnapshotStatus.stale, _msgRetry);
    }
  }
}
