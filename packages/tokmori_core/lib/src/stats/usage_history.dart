import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../models.dart';
import 'privacy.dart';

/// One recorded value of a limit window.
class UsageSample {
  /// UTC.
  final DateTime time;
  final ProviderId provider;

  /// [UsageWindow.id], e.g. "5h", "7d", "7d:fable".
  final String window;
  final String label;
  final double percent;

  /// UTC.
  final DateTime? resetAt;

  UsageSample({
    required DateTime time,
    required this.provider,
    required this.window,
    required this.label,
    required double percent,
    DateTime? resetAt,
  }) : time = time.toUtc(),
       percent = percent.clamp(0.0, 100.0).toDouble(),
       resetAt = resetAt?.toUtc();

  Map<String, Object?> toJson() => {
    't': time.toIso8601String(),
    'p': provider.name,
    'w': window,
    'l': label,
    'v': percent,
    if (resetAt != null) 'r': resetAt!.toIso8601String(),
  };

  /// Reads a line back; window id and label are checked again
  /// ([storedWindow]), so nothing but known ids and the app's own labels come
  /// out of the file.
  static UsageSample? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = j['t'];
    final provider = ProviderId.values.asNameMap()[j['p']];
    final w = j['w'];
    final l = j['l'];
    final v = j['v'];
    final r = j['r'];
    if (t is! String || provider == null || w is! String || l is! String) {
      return null;
    }
    final window = storedWindow(w, gemini: provider == ProviderId.antigravity);
    if (v is! num || !v.isFinite) return null;
    final time = DateTime.tryParse(t);
    if (time == null) return null;
    return UsageSample(
      time: time,
      provider: provider,
      window: window.id,
      label: window.label,
      percent: v.toDouble(),
      resetAt: r is String ? DateTime.tryParse(r) : null,
    );
  }
}

/// Limit usage over time, one JSON line per value, in `usage.jsonl`.
///
/// A value is written when it changed or [every] has passed since the last
/// line of that window, so a running app leaves at least one line per
/// [every] and a stretch without lines means the app was off.
class UsageHistory {
  static const fileName = 'usage.jsonl';
  static const keep = Duration(days: 90);
  static const every = Duration(minutes: 10);

  final String dir;
  final Map<String, UsageSample> _last = {};
  bool _loaded = false;

  UsageHistory(this.dir);

  File get _file => File(p.join(dir, fileName));

  static String _key(ProviderId provider, String window) =>
      '${provider.name}|$window';

  /// Every readable line, oldest first. A corrupt line (cut off by a
  /// crash, even inside a multi-byte character) is skipped on its own.
  List<UsageSample> readAll() {
    final f = _file;
    if (!f.existsSync()) return [];
    final bytes = f.readAsBytesSync();
    final out = <UsageSample>[];
    var start = 0;
    while (start < bytes.length) {
      var end = bytes.indexOf(10, start);
      if (end < 0) end = bytes.length;
      final s = _parse(Uint8List.sublistView(bytes, start, end));
      if (s != null) out.add(s);
      start = end + 1;
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  static UsageSample? _parse(Uint8List line) {
    if (line.isEmpty) return null;
    try {
      return UsageSample.fromJson(jsonDecode(utf8.decode(line)));
    } on FormatException {
      return null;
    }
  }

  /// Drops lines older than [keep] (and corrupt ones) by rewriting the
  /// file. Call once at start.
  void prune(DateTime now) {
    final all = readAll();
    final cutoff = now.toUtc().subtract(keep);
    final kept = all.where((s) => !s.time.isBefore(cutoff)).toList();
    _last.clear();
    for (final s in kept) {
      _last[_key(s.provider, s.window)] = s;
    }
    _loaded = true;
    if (!_file.existsSync()) return;
    Directory(dir).createSync(recursive: true);
    final tmp = File('${_file.path}.tmp');
    final sink = StringBuffer();
    for (final s in kept) {
      sink.writeln(jsonEncode(s.toJson()));
    }
    tmp.writeAsStringSync(sink.toString(), flush: true);
    tmp.renameSync(_file.path);
  }

  void _ensureLoaded() {
    if (_loaded) return;
    for (final s in readAll()) {
      _last[_key(s.provider, s.window)] = s;
    }
    _loaded = true;
  }

  /// Records [snapshot]'s windows taken at [now]. Only `ok` snapshots
  /// count. Returns how many lines were written; throws
  /// [FileSystemException] when the file cannot be written (nothing is
  /// remembered then, so the next call tries again).
  int record(ProviderSnapshot snapshot, DateTime now) {
    if (snapshot.status != SnapshotStatus.ok) return 0;
    _ensureLoaded();
    final lines = StringBuffer();
    final written = <String, UsageSample>{};
    for (final w in snapshot.windows) {
      final window = safeWindow(w.id);
      final key = _key(snapshot.provider, window.id);
      final last = _last[key];
      final s = UsageSample(
        time: now,
        provider: snapshot.provider,
        window: window.id,
        label: window.label,
        percent: w.usedPercent,
        resetAt: w.resetAt,
      );
      final due =
          last == null ||
          last.percent != s.percent ||
          last.resetAt != s.resetAt ||
          !s.time.isBefore(last.time.add(every)) ||
          // The clock was set back: start counting from here.
          s.time.isBefore(last.time);
      if (!due || written.containsKey(key)) continue;
      written[key] = s;
      lines.writeln(jsonEncode(s.toJson()));
    }
    if (written.isEmpty) return 0;
    Directory(dir).createSync(recursive: true);
    _file.writeAsStringSync(
      lines.toString(),
      mode: FileMode.append,
      flush: true,
    );
    _last.addAll(written);
    return written.length;
  }

  /// The newest sample of each window (as kept in memory for [record]).
  List<UsageSample> latest() {
    _ensureLoaded();
    return _last.values.toList();
  }

  /// Takes the newest samples read elsewhere (by [latest] in a background
  /// isolate), so [record] does not read the file again.
  void adopt(Iterable<UsageSample> last) {
    _last
      ..clear()
      ..addEntries(last.map((s) => MapEntry(_key(s.provider, s.window), s)));
    _loaded = true;
  }

  /// Forgets what was recorded in memory (after the folder was emptied).
  void reset() {
    _last.clear();
    _loaded = false;
  }
}
