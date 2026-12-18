import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:tokmori_core/tokmori_core.dart';

import 'app_state.dart';
import 'settings.dart';

/// `%APPDATA%\io.github.lumero\Tokenmori\stats`, next to the settings
/// file. Overridden in tests.
final statsDirProvider = Provider<String>((ref) {
  final appData = Platform.environment['APPDATA'];
  final base = appData != null && appData.isNotEmpty
      ? appData
      : p.join(ref.watch(homeDirProvider), 'AppData', 'Roaming');
  return p.join(base, 'io.github.lumero', 'Tokenmori', 'stats');
});

/// Files the statistics write; "통계 기록 지우기" removes exactly these.
const tokenStoreFile = 'tokens.json';
List<String> statsFiles(String dir) => [
  p.join(dir, UsageHistory.fileName),
  p.join(dir, '${UsageHistory.fileName}.tmp'),
  p.join(dir, tokenStoreFile),
  p.join(dir, '$tokenStoreFile.tmp'),
];

/// Writes each successful poll's limit usage to the history (see
/// [UsageHistory.record]). Old lines are pruned once, off the UI thread,
/// before the first write.
class UsageRecorder {
  UsageRecorder(this.dir);

  final String dir;
  late final UsageHistory _history = UsageHistory(dir);
  final _recorded = <ProviderId, DateTime>{};
  Future<void>? _ready;
  Future<void> _queue = Future.value();

  Future<void> _prepare() => _ready ??= () async {
    _history.adopt(await _pruneInBackground(dir, DateTime.now().toUtc()));
  }();

  /// Records the snapshots that were fetched since the last call.
  Future<void> record(Iterable<ProviderSnapshot> snaps) {
    final fresh = [
      for (final s in snaps)
        if (s.status == SnapshotStatus.ok &&
            (_recorded[s.provider] == null ||
                s.fetchedAt.isAfter(_recorded[s.provider]!)))
          s,
    ];
    if (fresh.isEmpty) return _queue;
    for (final s in fresh) {
      _recorded[s.provider] = s.fetchedAt;
    }
    return _queue = _queue.then((_) async {
      try {
        await _prepare();
        for (final s in fresh) {
          _history.record(s, s.fetchedAt);
        }
      } on FileSystemException catch (e) {
        stderr.writeln('stats: usage not recorded (${e.osError?.message})');
      }
    });
  }

  /// After the files were removed: start over.
  Future<void> reset() => _queue = _queue.then((_) {
    _history.reset();
    _ready = null;
  });
}

/// Prunes the history in a background isolate and returns the newest
/// sample of each window. Top level, so the isolate gets only its
/// arguments.
Future<List<UsageSample>> _pruneInBackground(String dir, DateTime now) =>
    Isolate.run(() {
      final h = UsageHistory(dir);
      h.prune(now);
      return h.latest();
    });

final usageRecorderProvider = Provider<UsageRecorder>(
  (ref) => UsageRecorder(ref.watch(statsDirProvider)),
);

/// What the statistics page shows.
class StatsData {
  const StatsData({
    this.loaded = false,
    this.scanning = false,
    this.done = 0,
    this.total = 0,
    this.buckets = const {},
    this.samples = const [],
    this.failed = false,
  });

  /// At least one scan finished.
  final bool loaded;
  final bool scanning;

  /// Bytes read / to read in the running scan.
  final int done;
  final int total;
  final Map<BucketKey, TokenCounts> buckets;
  final List<UsageSample> samples;

  /// The last scan failed (the previous data stays).
  final bool failed;

  StatsData copyWith({
    bool? loaded,
    bool? scanning,
    int? done,
    int? total,
    Map<BucketKey, TokenCounts>? buckets,
    List<UsageSample>? samples,
    bool? failed,
  }) => StatsData(
    loaded: loaded ?? this.loaded,
    scanning: scanning ?? this.scanning,
    done: done ?? this.done,
    total: total ?? this.total,
    buckets: buckets ?? this.buckets,
    samples: samples ?? this.samples,
    failed: failed ?? this.failed,
  );
}

typedef _ScanJob = ({
  SendPort port,
  String dir,
  List<(ProviderId, String)> roots,
});

/// Runs in a background isolate: reads the logs into the token store,
/// saving it now and then (a scan stopped halfway keeps what it read), and
/// the usage history. Sends `(done, total)` progress, then the result.
void _scanIsolate(_ScanJob job) {
  final path = p.join(job.dir, tokenStoreFile);
  final store = TokenStore.load(
    path,
    variantRules: defaultPriceTable.variantRulesVersion,
  );
  final scanner = TokenScanner(
    roots: [for (final (id, root) in job.roots) LogRoot(id, root)],
    prices: defaultPriceTable,
  );
  var lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  final result = scanner.scan(
    store,
    progress: (done, total) {
      final now = DateTime.now();
      if (done < total && now.difference(lastSent).inMilliseconds < 100) {
        return;
      }
      lastSent = now;
      job.port.send((done, total));
    },
    checkpoint: () => store.save(path),
  );
  if (result.files > 0 || !File(path).existsSync()) store.save(path);
  final samples = UsageHistory(job.dir).readAll();
  Isolate.exit(job.port, (store.merged(), samples));
}

/// Scans while the statistics page is open: when it opens and every
/// [every] after, in a background isolate. Closing the page stops a
/// running scan (what it read so far is saved at its last checkpoint).
class StatsController extends Notifier<StatsData> {
  static const every = Duration(minutes: 5);

  Timer? _timer;
  Isolate? _isolate;
  ReceivePort? _port;
  int _openCount = 0;

  @override
  StatsData build() {
    ref.onDispose(() => _stop(notify: false));
    return const StatsData();
  }

  void open() {
    _openCount++;
    if (_openCount > 1) return;
    unawaited(scan());
    _timer = Timer.periodic(every, (_) => unawaited(scan()));
  }

  void close() {
    if (_openCount == 0) return;
    _openCount--;
    if (_openCount > 0) return;
    // Called while the page is disposed: the state changes a moment later.
    _stop(notify: false);
    scheduleMicrotask(() {
      if (ref.mounted && _port == null && state.scanning) {
        state = state.copyWith(scanning: false);
      }
    });
  }

  void _stop({bool notify = true}) {
    _timer?.cancel();
    _timer = null;
    _cancelScan(notify: notify);
  }

  void _cancelScan({bool notify = true}) {
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _port?.close();
    _port = null;
    if (notify && state.scanning) state = state.copyWith(scanning: false);
  }

  /// Starts a scan unless one is running.
  Future<void> scan() async {
    if (_isolate != null || !ref.read(settingsProvider).statsEnabled) return;
    final home = ref.read(homeDirProvider);
    final dir = ref.read(statsDirProvider);
    final port = ReceivePort();
    _port = port;
    state = state.copyWith(scanning: true, done: 0, total: 0, failed: false);
    final job = (
      port: port.sendPort,
      dir: dir,
      roots: [for (final r in defaultLogRoots(home)) (r.provider, r.path)],
    );
    final Isolate isolate;
    try {
      Directory(dir).createSync(recursive: true);
      isolate = await Isolate.spawn(
        _scanIsolate,
        job,
        onError: port.sendPort,
        onExit: port.sendPort,
        debugName: 'stats-scan',
      );
    } on Object catch (e) {
      stderr.writeln('stats: scan not started (${e.runtimeType})');
      port.close();
      _port = null;
      state = state.copyWith(scanning: false, failed: true);
      return;
    }
    if (!ref.mounted || !identical(_port, port)) {
      // Closed while starting.
      isolate.kill(priority: Isolate.immediate);
      return;
    }
    _isolate = isolate;
    await for (final msg in port) {
      if (!ref.mounted) break;
      if (msg is (int, int)) {
        state = state.copyWith(done: msg.$1, total: msg.$2);
      } else if (msg is (Map<BucketKey, TokenCounts>, List<UsageSample>)) {
        state = state.copyWith(
          loaded: true,
          scanning: false,
          buckets: msg.$1,
          samples: msg.$2,
        );
        break;
      } else if (msg is List) {
        // An uncaught error in the isolate: [message, stack].
        stderr.writeln('stats: scan failed (${msg.first})');
        state = state.copyWith(scanning: false, failed: true);
        break;
      } else if (msg == null) {
        // Exited without a result.
        state = state.copyWith(scanning: false, failed: !state.loaded);
        break;
      }
    }
    if (identical(_port, port)) {
      port.close();
      _port = null;
      _isolate = null;
    }
  }

  /// Stops any scan and removes the statistics files.
  Future<void> clear() async {
    _cancelScan();
    final dir = ref.read(statsDirProvider);
    await ref.read(usageRecorderProvider).reset();
    for (final f in statsFiles(dir)) {
      final file = File(f);
      if (file.existsSync()) file.deleteSync();
    }
    state = const StatsData();
    if (_openCount > 0) unawaited(scan());
  }
}

final statsProvider = NotifierProvider<StatsController, StatsData>(
  StatsController.new,
);
