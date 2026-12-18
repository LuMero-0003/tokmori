import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models.dart';
import 'collector.dart';
import 'parse_utils.dart';
import 'process_runner.dart';

const _whamUrl = 'https://chatgpt.com/backend-api/wham/usage';
const _httpTimeout = Duration(seconds: 15);
const _rpcTimeout = Duration(seconds: 20);

const _rpcStdin =
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":'
    '{"name":"tokmori","title":"Tokmori","version":"0.1.0"}}}\n'
    '{"jsonrpc":"2.0","method":"initialized"}\n'
    '{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}\n';

final _id2 = RegExp(r'"id"\s*:\s*2(?![0-9])');

const _msgNotInstalled = 'Codex CLI를 설치하고 로그인해 주세요';
const _msgRunCli = 'Codex를 한 번 실행해 주세요';
const _msgFailed = 'Codex 사용량을 가져오지 못했어요';

class CodexCollector implements UsageCollector {
  final http.Client client;
  final ProcessRunner run;
  final String homeDir;
  final DateTime Function() _clock;

  CodexCollector({
    required this.client,
    required this.run,
    required this.homeDir,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  @override
  ProviderId get id => ProviderId.codex;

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
    final rpc = await _runRpc(now);
    if (rpc.snapshot != null) return rpc.snapshot!;

    final auth = await _readAuth();
    if (auth == null) {
      return rpc.cliMissing
          ? staleFrom(
              id,
              previous,
              SnapshotStatus.notInstalled,
              _msgNotInstalled,
              now,
            )
          : staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }

    final http.Response res;
    try {
      res = await client
          .get(
            Uri.parse(_whamUrl),
            headers: {
              'Authorization': 'Bearer ${auth.token}',
              if (auth.accountId != null) 'ChatGPT-Account-Id': auth.accountId!,
              'User-Agent': 'codex-cli',
            },
          )
          .timeout(_httpTimeout);
    } on TimeoutException {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    } on http.ClientException {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    } on SocketException {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }

    if (res.statusCode == 401) {
      return staleFrom(
        id,
        previous,
        SnapshotStatus.needsLogin,
        _msgRunCli,
        now,
      );
    }
    if (res.statusCode != 200) {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }
    final Map<String, dynamic>? json;
    try {
      json = asMap(jsonDecode(res.body));
    } on FormatException {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }
    if (json == null) {
      return staleFrom(id, previous, SnapshotStatus.stale, _msgFailed, now);
    }
    final windows = parseCodexWham(json);
    if (windows.isEmpty) {
      return staleFrom(id, previous, SnapshotStatus.error, _msgFailed, now);
    }
    return ProviderSnapshot(
      provider: id,
      plan: codexPlanFromWham(json),
      windows: windows,
      fetchedAt: now,
      status: SnapshotStatus.ok,
    );
  }

  Future<_RpcResult> _runRpc(DateTime now) async {
    final candidates = [
      'codex',
      if (Platform.isWindows)
        p.join(homeDir, 'AppData', 'Roaming', 'npm', 'codex.cmd'),
    ];
    for (final exe in candidates) {
      final ProcessOutput out;
      try {
        out = await run(
          exe,
          const ['app-server'],
          timeout: _rpcTimeout,
          stdin: _rpcStdin,
          stopWhen: _id2.hasMatch,
        );
      } on ExecutableNotFound {
        continue;
      } on Object {
        // Could not start it; the wham fallback decides the outcome.
        return const _RpcResult();
      }
      if (out.timedOut || out.exitCode != 0) return const _RpcResult();
      return _RpcResult(snapshot: parseCodexRpc(out.stdout, now));
    }
    return const _RpcResult(cliMissing: true);
  }

  /// Read-only. Null when missing, unreadable, not JSON or without a token.
  Future<_Auth?> _readAuth() async {
    final String text;
    try {
      text = await File(p.join(homeDir, '.codex', 'auth.json')).readAsString();
    } on FileSystemException {
      return null;
    }
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      return null;
    }
    final tokens = asMap(asMap(json)?['tokens']);
    final token = tokens?['access_token'];
    if (token is! String || token.isEmpty) return null;
    final account = tokens?['account_id'];
    return _Auth(
      token,
      account is String && account.isNotEmpty ? account : null,
    );
  }
}

class _RpcResult {
  final ProviderSnapshot? snapshot;
  final bool cliMissing;
  const _RpcResult({this.snapshot, this.cliMissing = false});
}

class _Auth {
  final String token;
  final String? accountId;
  const _Auth(this.token, this.accountId);
}

/// Finds the JSON-RPC response with `"id":2` in `codex app-server` stdout and
/// reads `result.rateLimits`. Null when absent or no window is readable.
ProviderSnapshot? parseCodexRpc(String stdout, DateTime now) {
  for (final line in const LineSplitter().convert(stdout)) {
    if (!_id2.hasMatch(line)) continue;
    final Map<String, dynamic>? msg;
    try {
      msg = asMap(jsonDecode(line));
    } on FormatException {
      continue;
    }
    if (msg == null || msg['id'] != 2) continue;
    final limits = asMap(asMap(msg['result'])?['rateLimits']);
    if (limits == null) return null;
    final windows = <UsageWindow>[
      for (final key in const ['primary', 'secondary'])
        ?_rpcWindow(asMap(limits[key])),
    ];
    if (windows.isEmpty) return null;
    final plan = limits['planType'];
    return ProviderSnapshot(
      provider: ProviderId.codex,
      plan: plan is String && plan.isNotEmpty ? plan : null,
      windows: windows,
      fetchedAt: now,
      status: SnapshotStatus.ok,
    );
  }
  return null;
}

UsageWindow? _rpcWindow(Map<String, dynamic>? m) {
  final pct = asPercent(m?['usedPercent']);
  final mins = m?['windowDurationMins'];
  if (pct == null || mins is! num || mins <= 0) return null;
  return _window(pct, (mins * 60).round(), m?['resetsAt']);
}

/// Parses `GET /backend-api/wham/usage`. Skips anything it cannot read.
List<UsageWindow> parseCodexWham(Map<String, dynamic> json) {
  final rl = asMap(json['rate_limit']);
  final windows = <UsageWindow>[];
  for (final key in const ['primary_window', 'secondary_window']) {
    final m = asMap(rl?[key]);
    final pct = asPercent(m?['used_percent']);
    final secs = m?['limit_window_seconds'];
    if (pct == null || secs is! num || secs <= 0) continue;
    windows.add(_window(pct, secs.round(), m?['reset_at']));
  }
  return windows;
}

String? codexPlanFromWham(Map<String, dynamic> json) {
  final plan = json['plan_type'];
  return plan is String && plan.isNotEmpty ? plan : null;
}

UsageWindow _window(double pct, int seconds, Object? resetUnix) {
  final String id;
  final String label;
  if (seconds == 18000) {
    (id, label) = ('5h', '5시간');
  } else if (seconds == 604800) {
    (id, label) = ('7d', '주간');
  } else {
    final hours = (seconds / 3600).round();
    (id, label) = ('${hours}h', '$hours시간');
  }
  return UsageWindow(
    id: id,
    label: label,
    duration: Duration(seconds: seconds),
    usedPercent: pct,
    resetAt: resetUnix is num && resetUnix.isFinite
        ? DateTime.fromMillisecondsSinceEpoch(
            (resetUnix * 1000).round(),
            isUtc: true,
          )
        : null,
  );
}
