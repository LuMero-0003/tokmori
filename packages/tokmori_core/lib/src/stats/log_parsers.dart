import '../models.dart';
import 'privacy.dart';
import 'token_counts.dart';

/// A single token value from a log: a non-negative whole number. Anything
/// else (missing, text, negative) counts as 0; [_tooBig] marks a record as
/// broken.
int _count(Object? v) {
  if (v is int) return v < 0 ? 0 : v;
  if (v is double && v.isFinite && v >= 0) return v.round();
  return 0;
}

/// More than any single request can use: such a record is skipped.
const _tooBig = 50000000;

bool _sane(TokenCounts c) => c.toList().every((v) => v <= _tooBig);

DateTime? _time(Object? v) =>
    v is String ? DateTime.tryParse(v)?.toUtc() : null;

String? _str(Object? v, {int max = 1024}) =>
    v is String && v.isNotEmpty && v.length <= max ? v : null;

/// A Claude Code request: the record and the key that identifies it across
/// the lines (and files) that repeat it.
class ClaudeUsage {
  final String dedupeKey;
  final TokenRecord record;
  const ClaudeUsage(this.dedupeKey, this.record);
}

/// Reads one decoded line of `~/.claude/projects/**/*.jsonl`. Only
/// `timestamp`, `cwd`, `requestId`, `message.id`, `message.model` and the
/// counters of `message.usage` are looked at.
///
/// A response is written once per content block, all with the same usage;
/// resumed and forked sessions copy earlier lines into a new file. The
/// caller counts each [ClaudeUsage.dedupeKey] once: the message id (one
/// per response), or the request id for a line without one.
///
/// The model id is kept only when it looks like one (else `unknown`); the
/// working folder is kept in memory for grouping and never stored.
ClaudeUsage? parseClaudeLine(Map<String, Object?> o) {
  if (o['type'] != 'assistant') return null;
  final m = o['message'];
  if (m is! Map) return null;
  final u = m['usage'];
  if (u is! Map) return null;
  final rawModel = m['model'];
  final time = _time(o['timestamp']);
  final messageId = _str(m['id'], max: 256);
  final requestId = _str(o['requestId'], max: 256);
  // `<synthetic>`: messages the CLI made up itself, no request behind them.
  if (rawModel is! String || rawModel.startsWith('<') || time == null) {
    return null;
  }
  if (messageId == null && requestId == null) return null;

  final created = _count(u['cache_creation_input_tokens']);
  var write5m = created;
  var write1h = 0;
  final split = u['cache_creation'];
  if (split is Map) {
    final five = _count(split['ephemeral_5m_input_tokens']);
    final hour = _count(split['ephemeral_1h_input_tokens']);
    if (five + hour > 0) {
      write1h = hour;
      // Anything not split out is charged at the 5 minute rate.
      write5m = created > five + hour ? created - hour : five;
    }
  }
  final counts = TokenCounts(
    input: _count(u['input_tokens']),
    cacheRead: _count(u['cache_read_input_tokens']),
    cacheWrite: write5m,
    cacheWrite1h: write1h,
    output: _count(u['output_tokens']),
  );
  if (counts.isZero || !_sane(counts)) return null;
  return ClaudeUsage(
    messageId != null ? 'm:$messageId' : 'r:$requestId',
    TokenRecord(
      time: time,
      provider: ProviderId.claude,
      model: safeModel(rawModel),
      cwd: _str(o['cwd']) ?? '',
      counts: counts,
      fast: u['speed'] == 'fast',
    ),
  );
}

/// Reads one Codex session file (`~/.codex/sessions/**/*.jsonl`) line by
/// line, in order. Only `timestamp`, `session_meta.cwd`,
/// `turn_context.model`/`cwd` and the counters of `token_count` events are
/// looked at.
///
/// Each `token_count` event carries `last_token_usage` (the request it
/// follows) and the running `total_token_usage`. An event that repeats the
/// previous total repeats its request too and is skipped. Summing the rest
/// gives the session's final total, without the share a sub-thread
/// inherits from its parent.
class CodexSessionParser {
  String? model;

  /// The session's working folder, in memory only.
  String? cwd;

  /// [projectId] of the folder: what is saved between scans in its place.
  String? project;
  List<int>? lastTotal;

  CodexSessionParser({this.model, this.cwd, this.project, this.lastTotal});

  void _setCwd(Object? v) {
    final c = _str(v);
    if (c == null) return;
    cwd = c;
    project = projectId(c);
  }

  static const _keys = [
    'input_tokens',
    'cached_input_tokens',
    'cache_write_input_tokens',
    'output_tokens',
    'reasoning_output_tokens',
    'total_tokens',
  ];

  TokenRecord? feed(Map<String, Object?> o) {
    final type = o['type'];
    final p = o['payload'];
    if (p is! Map) return null;
    if (type == 'session_meta') {
      _setCwd(p['cwd']);
      return null;
    }
    if (type == 'turn_context') {
      final m = p['model'];
      if (m is String && m.isNotEmpty) model = safeModel(m);
      _setCwd(p['cwd']);
      return null;
    }
    if (type != 'event_msg' || p['type'] != 'token_count') return null;
    final info = p['info'];
    if (info is! Map) return null;
    final total = info['total_token_usage'];
    final last = info['last_token_usage'];
    if (total is! Map || last is! Map) return null;
    final t = [for (final k in _keys) _count(total[k])];
    final prev = lastTotal;
    if (prev != null && _same(prev, t)) return null;
    final time = _time(o['timestamp']);
    // A broken event does not move the running total, so a good event
    // with the same total after it still counts.
    if (time == null) return null;
    lastTotal = t;
    final input = _count(last['input_tokens']);
    final cached = _count(last['cached_input_tokens']);
    final written = _count(last['cache_write_input_tokens']);
    final counts = TokenCounts(
      // input_tokens includes cached input (and cache writes).
      input: input - cached - written < 0 ? 0 : input - cached - written,
      cacheRead: cached,
      cacheWrite: written,
      output: _count(last['output_tokens']),
    );
    if (counts.isZero || !_sane(counts)) return null;
    return TokenRecord(
      time: time,
      provider: ProviderId.codex,
      model: model ?? 'unknown',
      cwd: cwd ?? '',
      project: project,
      counts: counts,
    );
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// The folder itself is not saved, only its [project] id.
  Map<String, Object?> toJson() => {
    'model': model,
    'project': project,
    'total': lastTotal,
  };

  static CodexSessionParser fromJson(Object? j) {
    if (j is! Map) return CodexSessionParser();
    final total = j['total'];
    return CodexSessionParser(
      model: j['model'] is String ? safeModel(j['model']) : null,
      project:
          j['project'] is String &&
              RegExp(r'^[0-9a-f]{16}$').hasMatch(j['project'] as String)
          ? j['project'] as String
          : null,
      lastTotal: total is List && total.every((e) => e is int)
          ? total.cast<int>()
          : null,
    );
  }
}
