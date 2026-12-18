import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models.dart';
import 'line_reader.dart';
import 'log_parsers.dart';
import 'price_table.dart';
import 'token_counts.dart';

/// Aggregation key: a local clock hour, provider, model, project folder and
/// price variant.
class BucketKey {
  /// Local time, `yyyy-MM-ddTHH`.
  final String hour;
  final ProviderId provider;
  final String model;

  /// Full working folder ('' when the log had none).
  final String project;
  final PriceVariant variant;

  const BucketKey(
    this.hour,
    this.provider,
    this.model,
    this.project,
    this.variant,
  );

  /// Local date of [hour].
  DateTime get day => DateTime(
    int.parse(hour.substring(0, 4)),
    int.parse(hour.substring(5, 7)),
    int.parse(hour.substring(8, 10)),
  );

  int get hourOfDay => int.parse(hour.substring(11, 13));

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

/// `yyyy-MM-ddTHH` of [utc] in local time.
String localHourKey(DateTime utc) {
  final l = utc.toLocal();
  return '${l.year.toString().padLeft(4, '0')}-${_two(l.month)}-'
      '${_two(l.day)}T${_two(l.hour)}';
}

final _hourKey = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}$');

/// What has been read from one log file.
class FileState {
  final ProviderId provider;

  /// Bytes read (just after the last complete line).
  int offset;

  /// SHA-256 of the first [headLength] bytes, to notice a file replaced
  /// under the same name.
  String head;
  int headLength;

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
    if (ids.isNotEmpty) 'ids': ids.toList(),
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
    final rows = j['b'];
    if (provider == null ||
        off is! int ||
        head is! String ||
        headLen is! int ||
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
          variant is! String ||
          counts == null) {
        return null;
      }
      buckets[BucketKey(
            hour,
            provider,
            model,
            project,
            PriceVariant.fromCode(variant),
          )] =
          counts;
    }
    final ids = j['ids'];
    return FileState(
      provider,
      offset: off,
      head: head,
      headLength: headLen,
      ids: ids is List ? {...ids.whereType<String>()} : null,
      codex: CodexSessionParser.fromJson(j['codex']),
      buckets: buckets,
    );
  }
}

/// Token totals read from local logs, per file, with how far each file
/// was read. Saved as one JSON file (written to a temporary file, then
/// renamed); an unreadable or older file is dropped and rebuilt.
class TokenStore {
  static const formatVersion = 1;

  /// [PriceTable.variantRulesVersion] the buckets were sorted with.
  int variantRules;
  final Map<String, FileState> files;

  TokenStore({required this.variantRules, Map<String, FileState>? files})
    : files = files ?? {};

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
  };

  static TokenStore? fromJson(Object? j) {
    if (j is! Map || j['v'] != formatVersion) return null;
    final rules = j['variantRules'];
    final files = j['files'];
    if (rules is! int || files is! Map) return null;
    final out = <String, FileState>{};
    for (final e in files.entries) {
      final f = FileState.fromJson(e.value);
      if (e.key is! String || f == null) return null;
      out[e.key as String] = f;
    }
    return TokenStore(variantRules: rules, files: out);
  }

  /// The store in [path], or an empty one when it is missing, unreadable or
  /// of another format.
  static TokenStore load(String path, {required int variantRules}) {
    final f = File(path);
    if (f.existsSync()) {
      try {
        final s = fromJson(jsonDecode(f.readAsStringSync()));
        if (s != null && s.variantRules == variantRules) return s;
      } on FormatException {
        // Rebuilt from the logs below.
      } on FileSystemException {
        // Same.
      }
    }
    return TokenStore(variantRules: variantRules);
  }

  void save(String path) {
    final dir = Directory(p.dirname(path));
    dir.createSync(recursive: true);
    final tmp = File('$path.tmp');
    tmp.writeAsStringSync(jsonEncode(toJson()), flush: true);
    tmp.renameSync(path);
  }
}

/// A folder of logs: every `*.jsonl` below it, read as [provider]'s.
class LogRoot {
  final ProviderId provider;
  final String path;
  const LogRoot(this.provider, this.path);
}

/// The log folders of this user ([home] is the profile folder).
List<LogRoot> defaultLogRoots(String home) => [
  LogRoot(ProviderId.claude, p.join(home, '.claude', 'projects')),
  LogRoot(ProviderId.codex, p.join(home, '.codex', 'sessions')),
  LogRoot(ProviderId.codex, p.join(home, '.codex', 'archived_sessions')),
];

class ScanResult {
  final int files;
  final int bytesRead;
  final int records;
  const ScanResult(this.files, this.bytesRead, this.records);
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

final _usage = utf8.encode('"usage"');
final _codexKinds = [
  utf8.encode('"token_count"'),
  utf8.encode('"turn_context"'),
  utf8.encode('"session_meta"'),
];

/// Reads what was added to the logs since the last scan into a
/// [TokenStore]. Runs synchronously (meant for a background isolate).
///
/// - A file that grew is read from where the last scan stopped; a line
///   still being written is left for later.
/// - A file that got shorter, or whose first bytes changed, was replaced:
///   its old totals are dropped and it is read again.
/// - A file that is gone keeps its totals (the history stays).
class TokenScanner {
  final List<LogRoot> roots;
  final PriceTable prices;
  final String Function(DateTime utc) hourKey;
  final int chunkSize;

  TokenScanner({
    required this.roots,
    required this.prices,
    this.hourKey = localHourKey,
    this.chunkSize = 1 << 20,
  });

  static const _headSize = 256;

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
    final found = <String, ProviderId>{};
    for (final r in roots) {
      for (final path in listLogFiles(r.path)) {
        found[path] = r.provider;
      }
    }
    final work = <(String, ProviderId, int)>[];
    var total = 0;
    for (final e in found.entries) {
      final size = _size(e.key);
      if (size == null) continue;
      var state = store.files[e.key];
      if (state != null &&
          (state.provider != e.value ||
              size < state.offset ||
              !_sameHead(e.key, state))) {
        store.files.remove(e.key);
        state = null;
      }
      final from = state?.offset ?? 0;
      if (size > from) {
        work.add((e.key, e.value, size));
        total += size - from;
      }
    }

    final seen = <String>{for (final f in store.files.values) ...f.ids};
    var done = 0;
    var sinceCheckpoint = 0;
    var records = 0;
    progress?.call(0, total);
    for (final (path, provider, size) in work) {
      final state = store.files[path] ??= FileState(provider);
      final RandomAccessFile raf;
      try {
        raf = File(path).openSync();
      } on FileSystemException {
        continue;
      }
      try {
        if (state.offset == 0) {
          final head = _hashHead(raf, size);
          state.head = head.$1;
          state.headLength = head.$2;
        }
        final start = state.offset;
        state.offset = readLines(
          raf,
          start,
          size,
          wanted: provider == ProviderId.codex
              ? (h) => _codexKinds.any((k) => containsBytes(h, k))
              : (_) => true,
          onLine: (line) {
            final r = provider == ProviderId.claude
                ? _claude(line, state, seen)
                : _codex(line, state);
            if (r != null) {
              _add(state, r);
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

  void _add(FileState state, TokenRecord r) {
    final key = BucketKey(
      hourKey(r.time),
      r.provider,
      r.model,
      r.cwd,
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

  static (String, int) _hashHead(RandomAccessFile raf, int size) {
    final n = size < _headSize ? size : _headSize;
    raf.setPositionSync(0);
    final bytes = raf.readSync(n);
    return (sha256.convert(bytes).toString(), bytes.length);
  }

  static bool _sameHead(String path, FileState state) {
    if (state.headLength == 0) return true;
    try {
      final raf = File(path).openSync();
      try {
        final bytes = raf.readSync(state.headLength);
        return bytes.length == state.headLength &&
            sha256.convert(bytes).toString() == state.head;
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return false;
    }
  }
}
