import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models.dart';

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
    if (v is! num || !v.isFinite) return null;
    final time = DateTime.tryParse(t);
    if (time == null) return null;
    return UsageSample(
      time: time,
      provider: provider,
      window: w,
      label: l,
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

  /// Every readable line, oldest first; corrupt lines are skipped.
  List<UsageSample> readAll() {
    final f = _file;
    if (!f.existsSync()) return [];
    final out = <UsageSample>[];
    for (final line in f.readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      try {
        final s = UsageSample.fromJson(jsonDecode(line));
        if (s != null) out.add(s);
      } on FormatException {
        // A line cut off by a crash; the rest of the file still counts.
        continue;
      }
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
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
  /// count. Returns how many lines were written.
  int record(ProviderSnapshot snapshot, DateTime now) {
    if (snapshot.status != SnapshotStatus.ok) return 0;
    _ensureLoaded();
    final lines = StringBuffer();
    var n = 0;
    for (final w in snapshot.windows) {
      final key = _key(snapshot.provider, w.id);
      final last = _last[key];
      final s = UsageSample(
        time: now,
        provider: snapshot.provider,
        window: w.id,
        label: w.label,
        percent: w.usedPercent,
        resetAt: w.resetAt,
      );
      final due =
          last == null ||
          last.percent != s.percent ||
          last.resetAt != s.resetAt ||
          !s.time.isBefore(last.time.add(every));
      if (!due) continue;
      _last[key] = s;
      lines.writeln(jsonEncode(s.toJson()));
      n++;
    }
    if (n > 0) {
      Directory(dir).createSync(recursive: true);
      _file.writeAsStringSync(
        lines.toString(),
        mode: FileMode.append,
        flush: true,
      );
    }
    return n;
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
