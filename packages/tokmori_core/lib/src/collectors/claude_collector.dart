import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models.dart';
import '../plan_rules.dart';
import 'collector.dart';
import 'http_get.dart';
import 'parse_utils.dart';
import 'process_runner.dart';

const _usageUrl = 'https://api.anthropic.com/api/oauth/usage';

/// Account profile, as the Claude Code CLI reads it; the current plan.
const _profileUrl = 'https://api.anthropic.com/api/oauth/profile';

/// The profile is asked at most this often per sign-in, whether the last
/// answer was a plan or a failure.
const _profileMaxAge = Duration(hours: 1);
const _httpTimeout = Duration(seconds: 15);
const _cliTimeout = Duration(seconds: 60);
const _cliArgs = ['-p', '/usage', '--output-format', 'json'];

const _msgLogin = 'Claude Code에 로그인해 주세요';
const _msgRunCli = 'Claude Code를 한 번 실행해 주세요';
const _msgFailed = 'Claude 사용량을 가져오지 못했어요';

const _h5 = Duration(hours: 5);
const _d7 = Duration(days: 7);

class ClaudeCollector implements UsageCollector {
  final http.Client client;
  final ProcessRunner run;
  final String homeDir;
  final DateTime Function() _clock;

  /// Limit for each usage request; the request is aborted when it is hit.
  final Duration httpTimeout;

  ClaudeCollector({
    required this.client,
    required this.run,
    required this.homeDir,
    DateTime Function()? clock,
    this.httpTimeout = _httpTimeout,
  }) : _clock = clock ?? DateTime.now;

  @override
  ProviderId get id => ProviderId.claude;

  /// Plan read from the profile for the sign-in [_profileKey] (an in-memory
  /// hash of its access token; never stored or logged), and when the
  /// profile was last asked for it.
  int? _profileKey;
  String? _profilePlan;
  DateTime? _profileAskedAt;

  static int _keyOf(String token) => token.hashCode;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    final now = _clock().toUtc();
    try {
      return await _collect(previous, now);
    } on Object {
      // Last line of defence: never throw, never leak details.
      return staleFrom(
        id,
        previous,
        SnapshotStatus.stale,
        _msgFailed,
        now,
        failure: FailureReason.unknown,
      );
    }
  }

  Future<ProviderSnapshot> _collect(
    ProviderSnapshot? previous,
    DateTime now,
  ) async {
    // The profile's plan only for the sign-in it was read with.
    ProviderSnapshot ok(
      String token,
      String? plan,
      List<UsageWindow> windows,
    ) => ProviderSnapshot(
      provider: id,
      plan: (_profileKey == _keyOf(token) ? _profilePlan : null) ?? plan,
      windows: windows,
      fetchedAt: now,
      status: SnapshotStatus.ok,
    );
    ProviderSnapshot fail(
      SnapshotStatus status,
      String message,
      FailureReason failure, {
      Duration? retryAfter,
      int? httpStatus,
    }) => staleFrom(
      id,
      previous,
      status,
      message,
      now,
      failure: failure,
      retryAfter: retryAfter,
      httpStatus: httpStatus,
    );
    ProviderSnapshot failed(_UsageResult r) => fail(
      r.failStatus,
      _msgFailed,
      r.failure,
      retryAfter: r.retryAfter,
      httpStatus: r.statusCode,
    );

    final creds = await _readCredentials();
    if (creds == null) {
      return fail(SnapshotStatus.needsLogin, _msgLogin, FailureReason.auth);
    }

    final first = await _fetchUsage(creds.token, now);
    if (first.windows != null) {
      await _refreshProfile(creds.token, now);
      return ok(creds.token, creds.plan, first.windows!);
    }
    if (first.statusCode != 401) return failed(first);

    // 401: let the CLI refresh its own token, then retry once.
    final cli = await _runCli();
    if (cli.notFound) {
      return fail(
        previous == null ? SnapshotStatus.needsLogin : SnapshotStatus.stale,
        _msgRunCli,
        FailureReason.cliMissing,
      );
    }
    final refreshed = await _readCredentials();
    final plan = refreshed?.plan ?? creds.plan;
    _UsageResult? retry;
    if (refreshed != null) {
      retry = await _fetchUsage(refreshed.token, now);
      if (retry.windows != null) {
        await _refreshProfile(refreshed.token, now);
        return ok(refreshed.token, plan, retry.windows!);
      }
    }
    // The retry gave nothing usable: fall back to the CLI's own report.
    final fromCli = cli.resultText == null
        ? const <UsageWindow>[]
        : parseClaudeCliUsage(cli.resultText!);
    if (fromCli.isNotEmpty) {
      return ok(refreshed?.token ?? creds.token, plan, fromCli);
    }
    if (retry == null || retry.statusCode == 401) {
      return fail(
        SnapshotStatus.stale,
        _msgRunCli,
        cli.timedOut ? FailureReason.cliTimeout : FailureReason.auth,
        httpStatus: retry?.statusCode,
      );
    }
    return failed(retry);
  }

  /// GET the usage endpoint and parse it. [_UsageResult.windows] is set only
  /// when at least one window was readable.
  Future<_UsageResult> _fetchUsage(String token, DateTime now) async {
    final res = await boundedGet(
      client,
      Uri.parse(_usageUrl),
      {'Authorization': 'Bearer $token', 'anthropic-beta': 'oauth-2025-04-20'},
      httpTimeout,
      now: now,
    );
    if (res.statusCode != 200 || res.body == null) {
      return _UsageResult(
        res.statusCode,
        httpFailure: res.failure,
        retryAfter: res.retryAfter,
      );
    }
    final Map<String, dynamic>? map;
    try {
      map = asMap(jsonDecode(res.body!));
    } on FormatException {
      return const _UsageResult(200);
    }
    if (map == null) return const _UsageResult(200);
    final windows = parseClaudeUsage(map);
    if (windows.isEmpty) return const _UsageResult(200, noWindows: true);
    return _UsageResult(200, windows: windows);
  }

  /// Reads the current plan from the profile endpoint at most once per
  /// [_profileMaxAge] for each sign-in, failures included. The credentials
  /// file keeps the plan from sign-in, which goes out of date when the
  /// subscription changes. A failed read keeps this sign-in's last profile
  /// plan (or the credentials' plan); it never affects the usage result:
  /// [boundedGet] and the parsing below do not throw.
  Future<void> _refreshProfile(String token, DateTime now) async {
    final key = _keyOf(token);
    if (key != _profileKey) {
      // Another sign-in (account switch or refreshed token): start over.
      _profileKey = key;
      _profilePlan = null;
      _profileAskedAt = null;
    }
    final at = _profileAskedAt;
    if (at != null && now.difference(at) < _profileMaxAge) return;
    _profileAskedAt = now;
    final res = await boundedGet(client, Uri.parse(_profileUrl), {
      'Authorization': 'Bearer $token',
      'anthropic-beta': 'oauth-2025-04-20',
    }, httpTimeout);
    if (res.statusCode != 200 || res.body == null) return;
    final Map<String, dynamic>? map;
    try {
      map = asMap(jsonDecode(res.body!));
    } on FormatException {
      return;
    }
    final plan = map == null ? null : claudePlanFromProfile(map);
    if (plan == null) return;
    _profilePlan = plan;
  }

  /// Read-only. Returns null when the file is missing, unreadable, not JSON
  /// or has no access token.
  Future<_Credentials?> _readCredentials() async {
    final file = File(p.join(homeDir, '.claude', '.credentials.json'));
    final String text;
    try {
      text = await file.readAsString();
    } on FileSystemException {
      return null;
    }
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      return null;
    }
    final oauth = asMap(asMap(json)?['claudeAiOauth']);
    final token = oauth?['accessToken'];
    if (token is! String || token.isEmpty) return null;
    final type = oauth?['subscriptionType'];
    final tier = oauth?['rateLimitTier'];
    return _Credentials(
      token,
      claudePlanFromCredentials(
        type is String ? type : null,
        tier is String ? tier : null,
      ),
    );
  }

  /// Runs `claude -p /usage` so the CLI refreshes its own token.
  Future<_CliResult> _runCli() async {
    final candidates = [
      'claude',
      p.join(
        homeDir,
        '.local',
        'bin',
        Platform.isWindows ? 'claude.exe' : 'claude',
      ),
    ];
    for (final exe in candidates) {
      final ProcessOutput out;
      try {
        out = await run(
          exe,
          _cliArgs,
          timeout: _cliTimeout,
          workingDirectory: Directory.systemTemp.path,
        );
      } on ExecutableNotFound {
        continue;
      } on Object {
        // Could not start it for another reason; still re-read credentials
        // and retry, the outcome is decided by the retry.
        return const _CliResult();
      }
      // A failed run still may have refreshed the token, but its output is
      // never taken as usage.
      if (out.timedOut) return const _CliResult(timedOut: true);
      if (out.exitCode != 0) return const _CliResult();
      return _CliResult(resultText: _resultText(out.stdout));
    }
    return const _CliResult(notFound: true);
  }

  /// The `result` text of a successful run; null for `is_error: true`.
  static String? _resultText(String stdout) {
    try {
      final json = asMap(jsonDecode(stdout.trim()));
      if (json == null || json['is_error'] == true) return null;
      final r = json['result'];
      return r is String ? r : null;
    } on FormatException {
      return null;
    }
  }
}

class _Credentials {
  final String token;
  String? plan;
  _Credentials(this.token, this.plan);
}

class _UsageResult {
  /// Null when the request failed or timed out ([httpFailure] says which).
  final int? statusCode;

  /// Non-empty when usable.
  final List<UsageWindow>? windows;

  /// 200 and valid JSON, but no readable window.
  final bool noWindows;
  final HttpFailure? httpFailure;
  final Duration? retryAfter;

  const _UsageResult(
    this.statusCode, {
    this.windows,
    this.noWindows = false,
    this.httpFailure,
    this.retryAfter,
  });

  SnapshotStatus get failStatus =>
      noWindows ? SnapshotStatus.error : SnapshotStatus.stale;

  FailureReason get failure => failureOfHttp(statusCode, httpFailure);
}

class _CliResult {
  final bool notFound;
  final bool timedOut;
  final String? resultText;
  const _CliResult({
    this.notFound = false,
    this.timedOut = false,
    this.resultText,
  });
}

/// Parses the body of `GET /api/oauth/usage`. Skips anything it cannot read.
List<UsageWindow> parseClaudeUsage(Map<String, dynamic> json) {
  final windows = <UsageWindow>[];

  void fixed(String key, String id, String label, Duration d) {
    final m = asMap(json[key]);
    final pct = asPercent(m?['utilization']);
    if (pct == null) return;
    windows.add(
      UsageWindow(
        id: id,
        label: label,
        duration: d,
        usedPercent: pct,
        resetAt: asDateTime(m?['resets_at']),
      ),
    );
  }

  fixed('five_hour', '5h', '5시간', _h5);
  fixed('seven_day', '7d', '주간', _d7);

  final limits = json['limits'];
  if (limits is List) {
    for (final raw in limits) {
      final m = asMap(raw);
      if (m == null || m['kind'] != 'weekly_scoped') continue;
      final pct = asPercent(m['percent']);
      final model = asMap(asMap(m['scope'])?['model']);
      final name = model?['display_name'];
      final scopeKey = m['scope_key'];
      final key = scopeKey is String && scopeKey.isNotEmpty
          ? scopeKey
          : (name is String ? _slug(name) : '');
      if (pct == null || key.isEmpty) continue;
      final display = name is String && name.isNotEmpty ? name : key;
      windows.add(
        UsageWindow(
          id: '7d:$key',
          label: '주간 · $display',
          duration: _d7,
          usedPercent: pct,
          resetAt: asDateTime(m['resets_at']),
        ),
      );
    }
  }
  return windows;
}

final _session = RegExp(r'Current session: (\d+)% used');
final _weekAll = RegExp(r'Current week \(all models\): (\d+)% used');
final _weekScoped = RegExp(r'Current week \(([^)]+)\): (\d+)% used');

/// Parses the `result` text of `claude -p /usage --output-format json`.
/// Reset times in that text are local and ambiguous, so `resetAt` is null.
List<UsageWindow> parseClaudeCliUsage(String resultText) {
  final windows = <UsageWindow>[];
  final s = _session.firstMatch(resultText);
  final sPct = asPercent(double.tryParse(s?.group(1) ?? ''));
  if (sPct != null) {
    windows.add(
      UsageWindow(id: '5h', label: '5시간', duration: _h5, usedPercent: sPct),
    );
  }
  final w = _weekAll.firstMatch(resultText);
  final wPct = asPercent(double.tryParse(w?.group(1) ?? ''));
  if (wPct != null) {
    windows.add(
      UsageWindow(id: '7d', label: '주간', duration: _d7, usedPercent: wPct),
    );
  }
  for (final m in _weekScoped.allMatches(resultText)) {
    final name = m.group(1)!.trim();
    if (name == 'all models') continue;
    final key = _slug(name);
    final pct = asPercent(double.tryParse(m.group(2)!));
    if (key.isEmpty || pct == null) continue;
    windows.add(
      UsageWindow(
        id: '7d:$key',
        label: '주간 · $name',
        duration: _d7,
        usedPercent: pct,
      ),
    );
  }
  return windows;
}

String _slug(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'^-+|-+$'), '');
