import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models.dart';
import 'collector.dart';
import 'parse_utils.dart';
import 'process_runner.dart';

const _usageUrl = 'https://api.anthropic.com/api/oauth/usage';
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

  ClaudeCollector({
    required this.client,
    required this.run,
    required this.homeDir,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  @override
  ProviderId get id => ProviderId.claude;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    final now = _clock().toUtc();
    try {
      return await _collect(previous, now);
    } on Object {
      // Last line of defence: never throw, never leak details.
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }
  }

  Future<ProviderSnapshot> _collect(
    ProviderSnapshot? previous,
    DateTime now,
  ) async {
    final creds = await _readCredentials();
    if (creds == null) {
      return staleFrom(id, previous, SnapshotStatus.needsLogin, _msgLogin, now);
    }

    var result = await _fetch(creds.token);
    if (result.statusCode == 401) {
      final cli = await _runCli();
      if (cli.notFound) {
        return staleFrom(
          id,
          previous,
          previous == null ? SnapshotStatus.needsLogin : SnapshotStatus.stale,
          _msgRunCli,
          now,
        );
      }
      final refreshed = await _readCredentials();
      if (refreshed != null) result = await _fetch(refreshed.token);
      if (result.statusCode == 401 || refreshed == null) {
        final fromCli = cli.resultText == null
            ? const <UsageWindow>[]
            : parseClaudeCliUsage(cli.resultText!);
        if (fromCli.isNotEmpty) {
          return ProviderSnapshot(
            provider: id,
            plan: refreshed?.plan ?? creds.plan,
            windows: fromCli,
            fetchedAt: now,
            status: SnapshotStatus.ok,
          );
        }
        return staleFrom(id, previous, SnapshotStatus.stale, _msgRunCli, now);
      }
      creds.plan = refreshed.plan ?? creds.plan;
    }

    if (result.statusCode != 200 || result.body == null) {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(result.body!);
    } on FormatException {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }
    final map = asMap(decoded);
    if (map == null) {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }
    final windows = parseClaudeUsage(map);
    if (windows.isEmpty) {
      return staleFrom(id, previous, SnapshotStatus.error, _msgFailed, now);
    }
    return ProviderSnapshot(
      provider: id,
      plan: creds.plan,
      windows: windows,
      fetchedAt: now,
      status: SnapshotStatus.ok,
    );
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
    final plan = oauth?['subscriptionType'];
    return _Credentials(token, plan is String && plan.isNotEmpty ? plan : null);
  }

  Future<_FetchResult> _fetch(String token) async {
    try {
      final res = await client
          .get(
            Uri.parse(_usageUrl),
            headers: {
              'Authorization': 'Bearer $token',
              'anthropic-beta': 'oauth-2025-04-20',
            },
          )
          .timeout(_httpTimeout);
      return _FetchResult(
        res.statusCode,
        res.statusCode == 200 ? res.body : null,
      );
    } on TimeoutException {
      return const _FetchResult(null, null);
    } on http.ClientException {
      return const _FetchResult(null, null);
    } on SocketException {
      return const _FetchResult(null, null);
    }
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
      if (out.timedOut) return const _CliResult();
      return _CliResult(resultText: _resultText(out.stdout));
    }
    return const _CliResult(notFound: true);
  }

  static String? _resultText(String stdout) {
    try {
      final r = asMap(jsonDecode(stdout.trim()))?['result'];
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

class _FetchResult {
  final int? statusCode;
  final String? body;
  const _FetchResult(this.statusCode, this.body);
}

class _CliResult {
  final bool notFound;
  final String? resultText;
  const _CliResult({this.notFound = false, this.resultText});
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
  if (s != null) {
    windows.add(
      UsageWindow(
        id: '5h',
        label: '5시간',
        duration: _h5,
        usedPercent: double.parse(s.group(1)!),
      ),
    );
  }
  final w = _weekAll.firstMatch(resultText);
  if (w != null) {
    windows.add(
      UsageWindow(
        id: '7d',
        label: '주간',
        duration: _d7,
        usedPercent: double.parse(w.group(1)!),
      ),
    );
  }
  for (final m in _weekScoped.allMatches(resultText)) {
    final name = m.group(1)!.trim();
    if (name == 'all models') continue;
    final key = _slug(name);
    if (key.isEmpty) continue;
    windows.add(
      UsageWindow(
        id: '7d:$key',
        label: '주간 · $name',
        duration: _d7,
        usedPercent: double.parse(m.group(2)!),
      ),
    );
  }
  return windows;
}

String _slug(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'^-+|-+$'), '');
