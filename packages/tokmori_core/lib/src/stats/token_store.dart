import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models.dart';
import 'line_reader.dart';
import 'log_parsers.dart';
import 'price_table.dart';
import 'privacy.dart';
import 'token_counts.dart';

/// Aggregation key: a UTC clock hour, provider, model, project and price
/// variant. Converted to local time only when queried, so a change of
/// time zone moves the history with it.
class BucketKey {
  /// UTC, `yyyy-MM-ddTHH`.
  final String hour;
  final ProviderId provider;
  final String model;

  /// [projectId] of the working folder ('' when the log had none).
  final String project;
  final PriceVariant variant;

  BucketKey(this.hour, this.provider, this.model, this.project, this.variant);

  /// Start of [hour] (UTC). Parsed once: a summary asks every bucket
  /// several times.
  late final DateTime utc = DateTime.utc(
    int.parse(hour.substring(0, 4)),
    int.parse(hour.substring(5, 7)),
    int.parse(hour.substring(8, 10)),
    int.parse(hour.substring(11, 13)),
  );

  @override
  bool operator ==(Object other) =>
      other is BucketKey &&
      other.hour == hour &&
      other.provider == provider &&
      other.model == model &&
      other.project == project &&
      other.variant == variant;

  @override
  int get hashCode => Object.hash(hour, provider, model, project, variant);
}

String _two(int v) => v.toString().padLeft(2, '0');

/// `yyyy-MM-ddTHH` of [t] in UTC.
String utcHourKey(DateTime t) {
  final u = t.toUtc();
  return '${u.year.toString().padLeft(4, '0')}-${_two(u.month)}-'
      '${_two(u.day)}T${_two(u.hour)}';
}

final _hourKey = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}$');
final _projectKey = RegExp(r'^([0-9a-f]{16})?$');

/// What has been read from one log file. Kept under a hash of the file's
/// identity ([logFileId]); the file's path is not stored.
class FileState {
  final ProviderId provider;

  /// Bytes read (just after the last complete line).
  int offset;

  /// SHA-256 of the first [headLength] bytes and of the [tailLength] bytes
  /// before [offset], to notice a file replaced under the same name.
  String head;
  int headLength;
  String tail;
  int tailLength;

  /// When the file was first found missing (UTC); null while it exists.
  DateTime? goneSince;

  /// Claude requests first counted from this file ([ClaudeUsage.dedupeKey]
  /// hashes).
  final Set<String> ids;
  CodexSessionParser codex;
  final Map<BucketKey, TokenCounts> buckets;

  FileState(
    this.provider, {
    this.offset = 0,
    this.head = '',
    this.headLength = 0,
    this.tail = '',
    this.tailLength = 0,
    this.goneSince,
    Set<String>? ids,
    CodexSessionParser? codex,
    Map<BucketKey, TokenCounts>? buckets,
  }) : ids = ids ?? <String>{},
       codex = codex ?? CodexSessionParser(),
       buckets = buckets ?? {};

  Map<String, Object?> toJson() => {
    'p': provider.name,
    'off': offset,
    'head': head,
    'headLen': headLength,
    'tail': tail,
    'tailLen': tailLength,
    if (goneSince != null) 'gone': goneSince!.toIso8601String(),
    if (ids.isNotEmpty) 'ids': ids.toList(),
    // The session's model, project id and running total.
    if (provider == ProviderId.codex) 'codex': codex.toJson(),
    'b': [
      for (final e in buckets.entries)
        [
          e.key.hour,
          e.key.model,
          e.key.project,
          e.key.variant.code,
          ...e.value.toList(),
        ],
    ],
  };

  static FileState? fromJson(Object? j) {
    if (j is! Map) return null;
    final provider = ProviderId.values.asNameMap()[j['p']];
    final off = j['off'];
    final head = j['head'];
    final headLen = j['headLen'];
    final tail = j['tail'];
    final tailLen = j['tailLen'];
    final rows = j['b'];
    if (provider == null ||
        off is! int ||
        head is! String ||
        headLen is! int ||
        tail is! String ||
        tailLen is! int ||
        rows is! List) {
      return null;
    }
    final buckets = <BucketKey, TokenCounts>{};
    for (final r in rows) {
      if (r is! List || r.length != 9) return null;
      final hour = r[0];
      final model = r[1];
      final project = r[2];
      final variant = r[3];
      final counts = TokenCounts.fromList(r, 4);
      if (hour is! String ||
          !_hourKey.hasMatch(hour) ||
          model is! String ||
          project is! String ||
          !_projectKey.hasMatch(project) ||
          variant is! String ||
          counts == null) {
        return null;
      }
      buckets[BucketKey(
            hour,
            provider,
            safeModel(model),
            project,
            PriceVariant.fromCode(variant),
          )] =
          counts;
    }
    final ids = j['ids'];
    final gone = j['gone'];
    final codex = j['codex'];
    return FileState(
      provider,
      offset: off,
      head: head,
      headLength: headLen,
      tail: tail,
      tailLength: tailLen,
      goneSince: gone is String ? DateTime.tryParse(gone)?.toUtc() : null,
      ids: ids is List ? {...ids.whereType<String>()} : null,
      codex: CodexSessionParser.fromJson(codex),
      buckets: buckets,
    );
  }
}

/// Token totals read from local logs, per file, with how far each file
/// was read, and the display names of the projects. Saved as one JSON
/// file (written to a temporary file, then renamed); an unreadable file or
/// one of another format is dropped and rebuilt from the logs.
class TokenStore {
  /// 2: files keyed by hash, UTC hours, projects by hash.
  static const formatVersion = 2;

  /// [PriceTable.variantRulesVersion] the buckets were sorted with.
  int variantRules;
  final Map<String, FileState> files;
  final Map<String, ProjectInfo> projects;

  /// The text last read from or written to the file, so an unchanged
  /// store is not written again ([saveIfChanged]).
  String? _savedText;

  TokenStore({
    required this.variantRules,
    Map<String, FileState>? files,
    Map<String, ProjectInfo>? projects,
  }) : files = files ?? {},
       projects = projects ?? {};

  /// All files' buckets added up.
  Map<BucketKey, TokenCounts> merged() {
    final out = <BucketKey, TokenCounts>{};
    for (final f in files.values) {
      f.buckets.forEach((k, v) => out[k] = (out[k] ?? TokenCounts.zero) + v);
    }
    return out;
  }

  Map<String, Object?> toJson() => {
    'v': formatVersion,
    'variantRules': variantRules,
    'files': {for (final e in files.entries) e.key: e.value.toJson()},
    'projects': {for (final e in projects.entries) e.key: e.value.toJson()},
  };

  static TokenStore? fromJson(Object? j) {
    if (j is! Map || j['v'] != formatVersion) return null;
    final rules = j['variantRules'];
    final files = j['files'];
    final projects = j['projects'];
    if (rules is! int || files is! Map || projects is! Map) return null;
    final out = <String, FileState>{};
    for (final e in files.entries) {
      final f = FileState.fromJson(e.value);
      if (e.key is! String || f == null) return null;
      out[e.key as String] = f;
    }
    final infos = <String, ProjectInfo>{};
    for (final e in projects.entries) {
      final info = ProjectInfo.fromJson(e.value);
      if (e.key is! String || info == null) return null;
      infos[e.key as String] = info;
    }
    return TokenStore(variantRules: rules, files: out, projects: infos);
  }

  /// The store in [path], or an empty one when it is missing, unreadable or
  /// of another format.
  static TokenStore load(String path, {required int variantRules}) {
    final f = File(path);
    if (f.existsSync()) {
      try {
        final text = f.readAsStringSync();
        final s = fromJson(jsonDecode(text));
        if (s != null && s.variantRules == variantRules) {
          return s.._savedText = text;
        }
      } on FormatException {
        // Rebuilt from the logs below.
      } on FileSystemException {
        // Same.
      }
    }
    return TokenStore(variantRules: variantRules);
  }

  void save(String path) => _write(path, jsonEncode(toJson()));

  /// [save] unless the store is what was last read from or written to
  /// the file (a scan that found nothing new); true when it wrote.
  bool saveIfChanged(String path) {
    final text = jsonEncode(toJson());
    if (text == _savedText) return false;
    _write(path, text);
    return true;
  }

  void _write(String path, String text) {
    Directory(p.dirname(path)).createSync(recursive: true);
    final tmp = File('$path.tmp');
    tmp.writeAsStringSync(text, flush: true);
    tmp.renameSync(path);
    _savedText = text;
  }
}

/// A folder of logs: every `*.jsonl` below it, read as [provider]'s.
class LogRoot {
  final ProviderId provider;
  final String path;
  const LogRoot(this.provider, this.path);
}

/// The log folders of this user ([home] is the profile folder). Codex
/// moves archived sessions to `archived_sessions`; a session file keeps
/// its identity across that move (see [logFileId]).
List<LogRoot> defaultLogRoots(String home) => [
  LogRoot(ProviderId.claude, p.join(home, '.claude', 'projects')),
  LogRoot(ProviderId.codex, p.join(home, '.codex', 'sessions')),
  LogRoot(ProviderId.codex, p.join(home, '.codex', 'archived_sessions')),
];

/// The key a log file's state is stored under. Codex session files are
/// named uniquely (`rollout-<time>-<session id>.jsonl`) and get moved when
/// archived, so their name identifies them; a Claude file is identified by
/// its path. Either way only a hash is kept.
String logFileId(ProviderId provider, String path) {
  final key = provider == ProviderId.codex
      ? 'codex|${p.basename(normalizePath(path))}'
      : 'claude|${normalizePath(path)}';
  return sha256.convert(utf8.encode(key)).toString().substring(0, 32);
}

/// Every `*.jsonl` below [root]. On Windows the folder is opened with the
/// `\\?\` prefix: session folders nest deep enough to pass the 260
/// character path limit. A folder that cannot be listed (gone meanwhile,
/// no access) is left out; the next scan tries again.
List<String> listLogFiles(String root) {
  var base = root;
  if (Platform.isWindows && p.isAbsolute(root) && !root.startsWith(r'\\')) {
    base = '\\\\?\\${p.normalize(root)}';
  }
  final out = <String>[];
  void walk(Directory d) {
    final List<FileSystemEntity> entries;
    try {
      entries = d.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final e in entries) {
      if (e is Directory) {
        walk(e);
      } else if (e is File && e.path.toLowerCase().endsWith('.jsonl')) {
        out.add(e.path);
      }
    }
  }

  final dir = Directory(base);
  if (dir.existsSync()) walk(dir);
  return out;
}

class ScanResult {
  final int files;
  final int bytesRead;
  final int records;
  const ScanResult(this.files, this.bytesRead, this.records);
}

enum _Same { yes, no, unknown }

final _usage = utf8.encode('"usage"');
final _type = utf8.encode('"type"');
final _codexKinds = [
  utf8.encode('"token_count"'),
  utf8.encode('"turn_context"'),
  utf8.encode('"session_meta"'),
];

/// Codex lines worth decoding: one of the kinds read, or a line whose type
/// is not visible in its first bytes (fields in another order).
bool _codexWanted(Uint8List head) =>
    _codexKinds.any((k) => containsBytes(head, k)) ||
    !containsBytes(head, _type);

/// Reads what was added to the logs since the last scan into a
/// [TokenStore]. Runs synchronously (meant for a background isolate).
///
/// - A file that grew is read from where the last scan stopped; a line
///   still being written is left for later.
/// - A file that got shorter, or whose first bytes or the bytes before the
///   read position changed, was replaced. A replaced Codex file is read
///   again; a replaced Claude file makes all present Claude files be read
///   again (a request is counted in the first file it was found in, and
///   copies elsewhere were skipped).
/// - A file that cannot be checked right now keeps its state and waits.
/// - A file that is gone keeps its totals (the history stays); its
///   request ids are dropped after [forgetIdsAfter].
class TokenScanner {
  final List<LogRoot> roots;
  final PriceTable prices;

  /// The user's profile folder: its name is never kept as a project name.
  final String home;
  final int chunkSize;
  final DateTime Function() clock;

  TokenScanner({
    required this.roots,
    required this.prices,
    required this.home,
    this.chunkSize = 1 << 20,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  static const _headSize = 256;
  static const forgetIdsAfter = Duration(days: 30);

  ScanResult scan(
    TokenStore store, {
    bool Function()? cancelled,
    void Function(int done, int total)? progress,
    void Function()? checkpoint,
    int checkpointBytes = 256 << 20,
  }) {
    if (store.variantRules != prices.variantRulesVersion) {
      store.files.clear();
      store.variantRules = prices.variantRulesVersion;
    }
    final now = clock().toUtc();

    // id -> (path, provider, size). A Codex session present in both
    // folders (copied, not moved) is read once, from the larger copy.
    final found = <String, (String, ProviderId, int)>{};
    for (final r in roots) {
      for (final path in listLogFiles(r.path)) {
        final size = _size(path);
        if (size == null) continue;
        final id = logFileId(r.provider, path);
        final had = found[id];
        if (had == null || size > had.$3) found[id] = (path, r.provider, size);
      }
    }

    for (final e in store.files.entries) {
      if (found.containsKey(e.key)) {
        e.value.goneSince = null;
      } else {
        final since = e.value.goneSince ??= now;
        if (now.difference(since) > forgetIdsAfter) e.value.ids.clear();
      }
    }

    final skip = <String>{};
    var rebuildClaude = false;
    for (final e in found.entries) {
      final (path, provider, size) = e.value;
      final state = store.files[e.key];
      if (state == null) continue;
      final same = state.provider != provider
          ? _Same.no
          : _unchanged(path, state, size);
      if (same == _Same.unknown) {
        skip.add(e.key);
      } else if (same == _Same.no) {
        store.files.remove(e.key);
        if (provider == ProviderId.claude) rebuildClaude = true;
      }
    }
    if (rebuildClaude) {
      for (final e in found.entries) {
        if (e.value.$2 == ProviderId.claude && !skip.contains(e.key)) {
          store.files.remove(e.key);
        }
      }
    }

    final work = <(String, String, ProviderId, int)>[];
    var total = 0;
    for (final e in found.entries) {
      if (skip.contains(e.key)) continue;
      final (path, provider, size) = e.value;
      final from = store.files[e.key]?.offset ?? 0;
      if (size > from) {
        work.add((e.key, path, provider, size));
        total += size - from;
      }
    }
    // Claude files in a stable order, so the same file is "first" for a
    // copied request on every rebuild.
    work.sort((a, b) => a.$2.compareTo(b.$2));

    final seen = <String>{for (final f in store.files.values) ...f.ids};
    var done = 0;
    var sinceCheckpoint = 0;
    var records = 0;
    progress?.call(0, total);
    for (final (id, path, provider, size) in work) {
      final state = store.files[id] ??= FileState(provider);
      final RandomAccessFile raf;
      try {
        raf = File(path).openSync();
      } on FileSystemException {
        continue;
      }
      try {
        if (state.offset == 0) {
          final head = _hashAt(raf, 0, size < _headSize ? size : _headSize);
          state.head = head.$1;
          state.headLength = head.$2;
        }
        readLines(
          raf,
          state.offset,
          size,
          wanted: provider == ProviderId.codex ? _codexWanted : (_) => true,
          onLine: (line) {
            final r = provider == ProviderId.claude
                ? _claude(line, state, seen)
                : _codex(line, state);
            if (r != null) {
              _add(store, state, r);
              records++;
            }
          },
          cancelled: cancelled,
          onChunk: (n, consumed) {
            // Lines up to here are counted: a cancelled scan resumes here.
            state.offset = consumed;
            done += n;
            sinceCheckpoint += n;
            progress?.call(done, total);
          },
          headSize: _headSize,
          chunkSize: chunkSize,
        );
      } finally {
        // Also after a cancel: the check bytes always match the offset.
        final len = state.offset < _headSize ? state.offset : _headSize;
        final tail = _hashAt(raf, state.offset - len, len);
        state.tail = tail.$1;
        state.tailLength = tail.$2;
        raf.closeSync();
      }
      if (checkpoint != null && sinceCheckpoint >= checkpointBytes) {
        sinceCheckpoint = 0;
        checkpoint();
      }
    }
    progress?.call(total, total);
    return ScanResult(work.length, done, records);
  }

  TokenRecord? _claude(Uint8List line, FileState state, Set<String> seen) {
    if (!containsBytes(line, _usage)) return null;
    final o = _decode(line);
    if (o == null) return null;
    final u = parseClaudeLine(o);
    if (u == null) return null;
    final id = sha256
        .convert(utf8.encode(u.dedupeKey))
        .toString()
        .substring(0, 16);
    if (!seen.add(id)) return null;
    state.ids.add(id);
    return u.record;
  }

  TokenRecord? _codex(Uint8List line, FileState state) {
    final o = _decode(line);
    return o == null ? null : state.codex.feed(o);
  }

  void _add(TokenStore store, FileState state, TokenRecord r) {
    final project = r.cwd.isNotEmpty ? projectId(r.cwd) : (r.project ?? '');
    if (r.cwd.isNotEmpty) {
      store.projects[project] ??= projectInfo(r.cwd, home: home);
    }
    final key = BucketKey(
      utcHourKey(r.time),
      r.provider,
      safeModel(r.model),
      project,
      prices.variantOf(r),
    );
    state.buckets[key] = (state.buckets[key] ?? TokenCounts.zero) + r.counts;
  }

  static Map<String, Object?>? _decode(Uint8List line) {
    try {
      final o = jsonDecode(utf8.decode(line, allowMalformed: true));
      return o is Map<String, Object?> ? o : null;
    } on FormatException {
      return null;
    }
  }

  static int? _size(String path) {
    try {
      return File(path).lengthSync();
    } on FileSystemException {
      return null;
    }
  }

  static (String, int) _hashAt(RandomAccessFile raf, int at, int length) {
    raf.setPositionSync(at);
    final bytes = raf.readSync(length);
    return (sha256.convert(bytes).toString(), bytes.length);
  }

  /// Whether the file still starts with, and still has before the read
  /// position, the bytes seen last time.
  static _Same _unchanged(String path, FileState state, int size) {
    if (size < state.offset) return _Same.no;
    try {
      final raf = File(path).openSync();
      try {
        bool matches(int at, int length, String hash) {
          if (length == 0) return true;
          final r = _hashAt(raf, at, length);
          return r.$2 == length && r.$1 == hash;
        }

        return matches(0, state.headLength, state.head) &&
                matches(
                  state.offset - state.tailLength,
                  state.tailLength,
                  state.tail,
                )
            ? _Same.yes
            : _Same.no;
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return _Same.unknown;
    }
  }
}
