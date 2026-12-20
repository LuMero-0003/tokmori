import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models.dart';
import 'collector.dart';
import 'parse_utils.dart';
import 'process_runner.dart';

const _env = {'AGY_CLI_DISABLE_AUTO_UPDATE': 'true'};
const _usageArgs = ['usage', '--json'];
const _usageTimeout = Duration(seconds: 90);
const _printArgs = [
  '-p',
  '/usage',
  '--output-format',
  'json',
  '--print-timeout',
  '30s',
];
const _printTimeout = Duration(seconds: 45);

const _msgNotInstalled = 'Antigravity CLI(agy)를 설치해 주세요';
const _msgLogin = 'agy를 실행해 로그인해 주세요';
const _msgFailed = 'Gemini 사용량을 가져오지 못했어요';

final _loginHint = RegExp(r'log\s*-?in|sign\s*-?in|auth', caseSensitive: false);

class AntigravityCollector implements UsageCollector {
  final ProcessRunner run;
  final DateTime Function() _clock;
  final List<String>? executableCandidates;

  /// [executableCandidates] defaults to `agy` on PATH,
  /// `%LOCALAPPDATA%\agy\bin\agy.exe` and the first `agy.exe` under
  /// `%LOCALAPPDATA%\Microsoft\WinGet\Packages\Google.AntigravityCLI_*`.
  AntigravityCollector({
    required this.run,
    DateTime Function()? clock,
    this.executableCandidates,
  }) : _clock = clock ?? DateTime.now;

  @override
  ProviderId get id => ProviderId.antigravity;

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
    ProviderSnapshot fail(
      SnapshotStatus status,
      String message,
      FailureReason failure,
    ) => staleFrom(id, previous, status, message, now, failure: failure);

    final candidates = executableCandidates ?? defaultAgyCandidates();
    String? exe;
    ProcessOutput? first;
    for (final c in candidates) {
      try {
        first = await run(
          c,
          _usageArgs,
          timeout: _usageTimeout,
          environment: _env,
          workingDirectory: Directory.systemTemp.path,
        );
        exe = c;
        break;
      } on ExecutableNotFound {
        continue;
      }
    }
    if (exe == null || first == null) {
      return fail(
        SnapshotStatus.notInstalled,
        _msgNotInstalled,
        FailureReason.cliMissing,
      );
    }
    if (first.timedOut) {
      return fail(SnapshotStatus.stale, _msgFailed, FailureReason.cliTimeout);
    }

    var output = first;
    var json = first.exitCode == 0 ? _decode(first.stdout) : null;
    if (json == null || !_hasGroups(json)) {
      output = await run(
        exe,
        _printArgs,
        timeout: _printTimeout,
        environment: _env,
        workingDirectory: Directory.systemTemp.path,
      );
      if (output.timedOut) {
        return fail(SnapshotStatus.stale, _msgFailed, FailureReason.cliTimeout);
      }
      // A failed run's output is only used for the login hint below.
      json = output.exitCode == 0 ? _decode(output.stdout) : null;
    }

    if (json == null || !_hasGroups(json)) {
      final text =
          '${first.stdout}\n${first.stderr}\n'
          '${output.stdout}\n${output.stderr}';
      return _loginHint.hasMatch(text)
          ? fail(SnapshotStatus.needsLogin, _msgLogin, FailureReason.auth)
          : fail(SnapshotStatus.stale, _msgFailed, FailureReason.unknown);
    }
    final windows = parseAgyUsage(json);
    if (windows.isEmpty) {
      return fail(SnapshotStatus.error, _msgFailed, FailureReason.badResponse);
    }
    return ProviderSnapshot(
      provider: id,
      windows: windows,
      fetchedAt: now,
      status: SnapshotStatus.ok,
    );
  }
}

/// Default places to look for `agy`, in order.
List<String> defaultAgyCandidates() {
  final candidates = ['agy'];
  final local = Platform.environment['LOCALAPPDATA'];
  if (local == null || local.isEmpty) return candidates;
  candidates.add(p.join(local, 'agy', 'bin', 'agy.exe'));
  final packages = Directory(p.join(local, 'Microsoft', 'WinGet', 'Packages'));
  try {
    final dirs =
        packages
            .listSync()
            .whereType<Directory>()
            .where(
              (d) => p.basename(d.path).startsWith('Google.AntigravityCLI_'),
            )
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final d in dirs) {
      final exe = d
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => p.basename(f.path).toLowerCase() == 'agy.exe')
          .firstOrNull;
      if (exe != null) {
        candidates.add(exe.path);
        break;
      }
    }
  } on FileSystemException {
    // No WinGet packages folder: the candidates found so far are all there
    // is; if none runs the collector reports notInstalled.
    return candidates;
  }
  return candidates;
}

/// Decodes a JSON object from CLI stdout, tolerating text around it.
Map<String, dynamic>? _decode(String stdout) {
  final text = stdout.trim();
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  for (final candidate in [
    text,
    if (start >= 0 && end > start) text.substring(start, end + 1),
  ]) {
    if (candidate.isEmpty) continue;
    try {
      final m = asMap(jsonDecode(candidate));
      if (m != null) return m;
    } on FormatException {
      continue;
    }
  }
  return null;
}

List<Object?>? _groups(Map<String, dynamic> json) {
  final nested = asMap(asMap(json['command'])?['data'])?['groups'];
  if (nested is List) return nested;
  final top = json['groups'];
  return top is List ? top : null;
}

bool _hasGroups(Map<String, dynamic> json) => _groups(json) != null;

const _windows = {
  'weekly': ('weekly', '주간', Duration(days: 7)),
  '5h': ('5h', '5시간', Duration(hours: 5)),
  '24h': ('24h', '24시간', Duration(hours: 24)),
};

/// Parses `agy usage --json` (groups under `command.data` or top level).
/// Skips anything it cannot read.
List<UsageWindow> parseAgyUsage(Map<String, dynamic> json) {
  final groups = _groups(json) ?? const [];
  final windows = <UsageWindow>[];
  // Counts groups with at least one readable window only, so an empty or
  // broken first entry does not turn the real first group into a scoped one.
  var i = -1;
  for (final rawGroup in groups) {
    final group = asMap(rawGroup);
    final buckets = group?['buckets'];
    if (group == null || buckets is! List) continue;
    final readable = <(String, String, Duration, double, DateTime?)>[];
    for (final raw in buckets) {
      final b = asMap(raw);
      final spec = _windows[b?['window']];
      final remaining = asFraction(
        b?['remaining_fraction'] ?? b?['remainingFraction'],
      );
      if (spec == null || remaining == null) continue;
      final (baseId, baseLabel, duration) = spec;
      readable.add((
        baseId,
        baseLabel,
        duration,
        (1 - remaining) * 100,
        asDateTime(b?['reset_time'] ?? b?['resetTime']),
      ));
    }
    if (readable.isEmpty) continue;
    i++;
    final rawName = group['name'];
    final name = rawName is String && rawName.trim().isNotEmpty
        ? rawName.trim()
        : '${i + 1}';
    final scoped = i > 0;
    for (final (baseId, baseLabel, duration, used, resetAt) in readable) {
      windows.add(
        UsageWindow(
          id: scoped ? '$baseId:${_slug(name)}' : baseId,
          label: scoped ? '$baseLabel · $name' : baseLabel,
          duration: duration,
          usedPercent: used,
          resetAt: resetAt,
        ),
      );
    }
  }
  return windows;
}

String _slug(String s) {
  final slug = s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return slug.isEmpty ? 'group' : slug;
}
