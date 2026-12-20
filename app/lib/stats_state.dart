import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:tokmori_core/tokmori_core.dart';

import 'app_state.dart';
import 'settings.dart';

/// Where the statistics are kept. Overridden in `main` with
/// [defaultStatsDir] and in tests with a temporary folder, so a test never
/// creates the real one.
final statsDirProvider = Provider<String>(
  (ref) => throw UnimplementedError('statsDirProvider must be overridden'),
);

/// `%APPDATA%\io.github.lumero\Tokenmori\stats`, next to the settings
/// file.
String defaultStatsDir(String home) {
  final appData = Platform.environment['APPDATA'];
  final base = appData != null && appData.isNotEmpty
      ? appData
      : p.join(home, 'AppData', 'Roaming');
  return p.join(base, 'io.github.lumero', 'Tokenmori', 'stats');
}

/// The last good usage values (see `SnapshotCacheWriter`): next to the
/// statistics folder, not in it, so "통계 기록 지우기" keeps it.
String lastUsageFile(String statsDir) =>
    p.join(p.dirname(statsDir), 'last_usage.json');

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
///
/// Only polls that finish while recording is on are written: the poller
/// hands over every service's latest snapshot on each update, so one
/// fetched while it was off would otherwise be written once it is on
/// again.
class UsageRecorder {
  UsageRecorder(this.dir);

  final String dir;
  late final UsageHistory _history = UsageHistory(dir);
  bool _enabled = true;

  /// The snapshot last seen per service (recorded, or present when
  /// recording was turned on). Compared by equality, not order, so a clock
  /// set back does not stop recording.
  final _seen = <ProviderId, DateTime>{};
  Future<void>? _ready;
  Future<void> _queue = Future.value();

  bool get enabled => _enabled;

  /// Turns recording on or off. [current] are the snapshots at hand: when
  /// it turns on they are taken as already seen.
  void setEnabled(bool on, Iterable<ProviderSnapshot> current) {
    if (on == _enabled) return;
    _enabled = on;
    if (on) {
      for (final s in current) {
        _seen[s.provider] = s.fetchedAt;
      }
    }
  }

  /// Prunes once; a failure is forgotten so the next write tries again.
  Future<void> _prepare() =>
      _ready ??= _pruneInBackground(dir, DateTime.now().toUtc())
          .then(_history.adopt)
          .catchError((Object e) {
            _ready = null;
            throw e;
          });

  /// Records the snapshots that were fetched since the last call.
  Future<void> record(Iterable<ProviderSnapshot> snaps) {
    if (!_enabled) return _queue;
    final fresh = [
      for (final s in snaps)
        if (s.status == SnapshotStatus.ok && _seen[s.provider] != s.fetchedAt)
          s,
    ];
    if (fresh.isEmpty) return _queue;
    for (final s in fresh) {
      _seen[s.provider] = s.fetchedAt;
    }
    return _queue = _queue.then((_) async {
      if (!_enabled) return;
      try {
        await _prepare();
        if (!_enabled) return;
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
  (ref) =>
      UsageRecorder(ref.watch(statsDirProvider))
        ..setEnabled(ref.read(settingsProvider).statsEnabled, const []),
);

/// What the statistics page shows.
class StatsData {
  const StatsData({
    this.version = 0,
    this.loaded = false,
    this.scanning = false,
    this.buckets = const {},
    this.projects = const {},
    this.samples = const [],
    this.failed = false,
    this.historyFailed = false,
    this.scannedAt,
    this.fingerprint,
  });

  /// Changes whenever [buckets], [projects] or [samples] do (not for a
  /// scan that found nothing new).
  final int version;

  /// When the last scan ended; a summary counts samples up to then even
  /// when the clock tick is older.
  final DateTime? scannedAt;

  /// What the last scan read, to tell whether the next one changed it.
  final String? fingerprint;

  /// At least one scan finished.
  final bool loaded;
  final bool scanning;
  final Map<BucketKey, TokenCounts> buckets;
  final Map<String, ProjectInfo> projects;
  final List<UsageSample> samples;

  /// The last scan failed (the previous data stays).
  final bool failed;

  /// The usage history could not be read (the token totals still show).
  final bool historyFailed;

  StatsData copyWith({bool? loaded, bool? scanning, bool? failed}) => StatsData(
    version: version,
    loaded: loaded ?? this.loaded,
    scanning: scanning ?? this.scanning,
    buckets: buckets,
    projects: projects,
    samples: samples,
    failed: failed ?? this.failed,
    historyFailed: historyFailed,
    scannedAt: scannedAt,
    fingerprint: fingerprint,
  );
}

/// Bytes read / to read in the running scan. Kept apart from [StatsData]
/// so progress does not rebuild the page.
class StatsProgress extends Notifier<(int, int)> {
  @override
  (int, int) build() => (0, 0);

  void set(int done, int total) => state = (done, total);
}

final statsProgressProvider = NotifierProvider<StatsProgress, (int, int)>(
  StatsProgress.new,
);

typedef _LocalAllocC = IntPtr Function(Uint32 flags, IntPtr bytes);
typedef _LocalAllocDart = int Function(int flags, int bytes);
typedef _LocalFreeC = IntPtr Function(IntPtr mem);
typedef _LocalFreeDart = int Function(int mem);

/// A word of process memory the scan isolate reads between chunks. A scan
/// stopped this way ends on its own and closes the log it was reading; a
/// killed isolate keeps its open files until some later garbage
/// collection, and an open file cannot be deleted on Windows (not by the
/// CLIs cleaning up their logs either).
final class _StopFlag {
  _StopFlag() : address = _alloc(0x40 /* LPTR: zeroed */, 4) {
    if (address == 0) throw const OSError('LocalAlloc failed');
  }

  static final _k32 = DynamicLibrary.open('kernel32.dll');
  static final _alloc = _k32.lookupFunction<_LocalAllocC, _LocalAllocDart>(
    'LocalAlloc',
  );
  static final _free = _k32.lookupFunction<_LocalFreeC, _LocalFreeDart>(
    'LocalFree',
  );

  final int address;

  void raise() => Pointer<Int32>.fromAddress(address).value = 1;

  /// Only once the isolate reading it has exited.
  void free() => _free(address);

  static bool isRaised(int address) =>
      Pointer<Int32>.fromAddress(address).value != 0;
}

typedef _ScanJob = ({
  SendPort port,
  int stop,
  String dir,
  String home,
  List<(ProviderId, String)> roots,
});

typedef _ScanResult = (
  Map<BucketKey, TokenCounts>,
  Map<String, ProjectInfo>,
  List<UsageSample>?,
  String,
);

/// Runs in a background isolate: reads the logs into the token store,
/// saving it now and then (a scan stopped halfway keeps what it read), and
/// the usage history. Sends `(done, total)` progress, then the result
/// (samples null when the history could not be read).
void _scanIsolate(_ScanJob job) {
  final path = p.join(job.dir, tokenStoreFile);
  final store = TokenStore.load(
    path,
    variantRules: defaultPriceTable.variantRulesVersion,
  );
  final scanner = TokenScanner(
    roots: [for (final (id, root) in job.roots) LogRoot(id, root)],
    prices: defaultPriceTable,
    home: job.home,
  );
  var lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  try {
    scanner.scan(
      store,
      cancelled: () => _StopFlag.isRaised(job.stop),
      progress: (done, total) {
        final now = DateTime.now();
        if (done < total && now.difference(lastSent).inMilliseconds < 250) {
          return;
        }
        lastSent = now;
        job.port.send((done, total));
      },
      checkpoint: () => store.saveIfChanged(path),
    );
  } on ScanCancelled {
    // Keeps what was read; offsets match the totals.
    store.saveIfChanged(path);
    Isolate.exit();
  }
  // A scan that found nothing new leaves the file as it is.
  store.saveIfChanged(path);
  List<UsageSample>? samples;
  try {
    samples = UsageHistory(job.dir).readAll();
  } on FileSystemException catch (e) {
    stderr.writeln('stats: usage history not read (${e.osError?.message})');
  }
  // Same store and same history as the last scan: same fingerprint.
  final last = samples == null || samples.isEmpty ? null : samples.last;
  final fingerprint = [
    jsonEncode(store.toJson()).hashCode,
    samples?.length,
    samples?.isEmpty ?? true ? null : samples!.first.time.toIso8601String(),
    last?.time.toIso8601String(),
    last?.percent,
  ].join('|');
  final _ScanResult result = (
    store.merged(),
    store.projects,
    samples,
    fingerprint,
  );
  Isolate.exit(job.port, result);
}

/// Keeps an auto-disposed provider for [retain] after its last listener
/// left (or after it was only read), so a page opened again soon finds its
/// data; then it is released.
void retainFor(Ref ref, Duration retain) {
  final link = ref.keepAlive();
  Timer? timer;
  void arm() {
    timer?.cancel();
    timer = Timer(retain, link.close);
  }

  arm();
  ref.onAddListener(() => timer?.cancel());
  ref.onCancel(arm);
  ref.onDispose(() => timer?.cancel());
}

/// Scans while the statistics page is open: when it opens and every
/// [every] after, in a background isolate, one at a time, and not while
/// the window is hidden (a scan that came due meanwhile runs when it is
/// shown). Closing the page, turning statistics off, clearing them and
/// quitting stop a running scan and wait until its isolate is gone (what
/// it read so far is saved). The data is released [retain] after the page
/// closed.
class StatsController extends Notifier<StatsData> {
  static const every = Duration(minutes: 5);
  static const retain = Duration(minutes: 2);

  /// How long a stopped scan gets to end on its own before it is killed.
  static const stopGrace = Duration(seconds: 10);

  Timer? _timer;
  Isolate? _isolate;
  _StopFlag? _stopFlag;
  Future<void>? _run;

  /// Bumped to abandon the running scan.
  int _generation = 0;
  int _openCount = 0;
  int _version = 0;

  /// A scan came due while the window was hidden; it runs when shown.
  bool _due = false;

  @override
  StatsData build() {
    retainFor(ref, retain);
    // Hiding leaves the deadline as it is (see [_arm]); showing runs a
    // scan that came due meanwhile.
    ref.listen(appVisibleProvider, (_, visible) {
      if (_openCount == 0 || !visible || !_due) return;
      unawaited(scan());
    });
    ref.listen(settingsProvider.select((s) => s.statsEnabled), (_, on) {
      if (!on) {
        unawaited(stop());
      } else if (_openCount > 0) {
        unawaited(scan());
      }
    });
    ref.onDispose(() {
      _timer?.cancel();
      _generation++;
      _stopFlag?.raise();
    });
    return const StatsData();
  }

  void open() {
    _openCount++;
    if (_openCount > 1) return;
    unawaited(scan());
  }

  /// The next scan, [every] after this one: run then if the window is
  /// shown, else marked due for when it is. One timer, never reset by
  /// hiding, so hiding and showing cannot push scans back.
  void _arm() {
    _timer?.cancel();
    _due = false;
    if (_openCount == 0) return;
    _timer = Timer(every, () {
      _timer = null;
      if (ref.read(appVisibleProvider)) {
        unawaited(scan());
      } else {
        _due = true;
      }
    });
  }

  void close() {
    if (_openCount == 0) return;
    _openCount--;
    if (_openCount > 0) return;
    _timer?.cancel();
    _timer = null;
    _due = false;
    unawaited(stop());
  }

  /// Stops a running scan and waits until its isolate has exited.
  Future<void> stop() async {
    _generation++;
    _stopFlag?.raise();
    final run = _run;
    if (run == null) return;
    await run.timeout(
      stopGrace,
      onTimeout: () {
        _isolate?.kill(priority: Isolate.immediate);
        return run;
      },
    );
  }

  /// How often [scan] was asked for (tests check the schedule with it).
  @visibleForTesting
  int scanRequests = 0;

  /// Starts a scan unless one is running (or starting); completes when it
  /// ends.
  Future<void> scan() {
    scanRequests++;
    _arm();
    if (!ref.read(settingsProvider).statsEnabled) return Future.value();
    return _run ??= _scan().whenComplete(() => _run = null);
  }

  Future<void> _scan() async {
    final generation = _generation;
    final progress = ref.read(statsProgressProvider.notifier);
    state = state.copyWith(scanning: true, failed: false);
    progress.set(0, 0);
    final port = ReceivePort();
    _StopFlag? flag;
    // Any failure to start ends as "failed" on this page; it never
    // reaches the rest of the app.
    try {
      final home = ref.read(homeDirProvider);
      final dir = ref.read(statsDirProvider);
      flag = _StopFlag();
      _stopFlag = flag;
      final job = (
        port: port.sendPort,
        stop: flag.address,
        dir: dir,
        home: home,
        roots: [for (final r in defaultLogRoots(home)) (r.provider, r.path)],
      );
      Directory(dir).createSync(recursive: true);
      _isolate = await Isolate.spawn(
        _scanIsolate,
        job,
        onError: port.sendPort,
        onExit: port.sendPort,
        debugName: 'stats-scan',
      );
    } on Object catch (e) {
      stderr.writeln('stats: scan not started (${e.runtimeType})');
      port.close();
      _stopFlag = null;
      flag?.free();
      if (ref.mounted) state = state.copyWith(scanning: false, failed: true);
      return;
    }
    // Stopped while it was starting.
    if (generation != _generation) flag.raise();
    _ScanResult? result;
    var crashed = false;
    // Until the isolate has exited, so nothing writes the files after.
    await for (final msg in port) {
      if (msg is (int, int)) {
        if (generation == _generation && ref.mounted) {
          progress.set(msg.$1, msg.$2);
        }
      } else if (msg is _ScanResult) {
        result = msg;
      } else if (msg is List) {
        // An uncaught error in the isolate: [message, stack].
        stderr.writeln('stats: scan failed (${msg.first})');
        crashed = true;
      } else if (msg == null) {
        break;
      }
    }
    port.close();
    _isolate = null;
    _stopFlag = null;
    flag.free();
    if (!ref.mounted) return;
    if (generation != _generation) {
      state = state.copyWith(scanning: false);
      return;
    }
    if (result == null) {
      state = state.copyWith(scanning: false, failed: crashed || !state.loaded);
      return;
    }
    final samples = result.$3;
    final scannedAt = ref.read(clockProvider)();
    if (state.loaded &&
        samples != null &&
        !state.historyFailed &&
        state.fingerprint == result.$4) {
      // Nothing new: the summaries stay as they are.
      state = state.copyWith(scanning: false, failed: false);
      return;
    }
    state = StatsData(
      version: ++_version,
      loaded: true,
      buckets: result.$1,
      projects: result.$2,
      samples: samples ?? state.samples,
      historyFailed: samples == null,
      scannedAt: scannedAt,
      fingerprint: result.$4,
    );
  }

  /// Stops any scan and removes the statistics files.
  Future<void> clear() async {
    await stop();
    final dir = ref.read(statsDirProvider);
    await ref.read(usageRecorderProvider).reset();
    for (final f in statsFiles(dir)) {
      final file = File(f);
      if (file.existsSync()) file.deleteSync();
    }
    if (!ref.mounted) return;
    state = StatsData(version: ++_version);
    if (_openCount > 0) unawaited(scan());
  }
}

final statsProvider = NotifierProvider.autoDispose<StatsController, StatsData>(
  StatsController.new,
);

// ---------------------------------------------------------------------------
// Summaries

/// Token sources the ranking and the pattern can show.
enum RankFilter { both, claude, codex }

Set<ProviderId> filterProviders(RankFilter f) => switch (f) {
  RankFilter.both => {ProviderId.claude, ProviderId.codex},
  RankFilter.claude => {ProviderId.claude},
  RankFilter.codex => {ProviderId.codex},
};

/// What the statistics page is set to show.
typedef StatsView = ({
  StatsPeriod period,
  ProviderId trend,
  RankBy rankBy,
  RankFilter filter,
});

/// Everything [summarize] needs, sent to a background isolate.
class SummaryInput {
  const SummaryInput(this.data, this.view, this.now);
  final StatsData data;
  final StatsView view;
  final DateTime now;

  StatsSummary run() => summarize(
    buckets: data.buckets,
    projects: data.projects,
    samples: data.samples,
    prices: defaultPriceTable,
    period: view.period,
    trendProvider: view.trend,
    rankBy: view.rankBy,
    rankProviders: filterProviders(view.filter),
    now: now,
  );
}

Future<StatsSummary> _summarizeInBackground(SummaryInput input) =>
    Isolate.run(input.run);

/// How summaries are worked out: in a background isolate. Widget tests
/// override it to run in place (their fake clock does not wait for other
/// isolates).
final statsSummarizerProvider =
    Provider<Future<StatsSummary> Function(SummaryInput)>(
      (ref) => _summarizeInBackground,
    );

/// The local calendar day of [t], for what only changes at midnight.
DateTime localDay(DateTime t) {
  final l = t.toLocal();
  return DateTime(l.year, l.month, l.day);
}

/// A view's summary, worked out off the UI thread when the data, the view
/// or the calendar day changes (not on every clock tick: between scans
/// the data does not change, and the periods end now, so only midnight
/// moves them). Kept per view for a while after it was last shown (a
/// switch back to a period shows at once). Its forecast is the one of
/// that moment; the page shows [statsForecastProvider]'s instead.
final statsSummaryProvider = FutureProvider.autoDispose
    .family<StatsSummary, StatsView>((ref, view) {
      retainFor(ref, const Duration(minutes: 1));
      ref.watch(statsProvider.select((d) => d.version));
      ref.watch(nowProvider.select(localDay));
      final tick = ref.read(nowProvider);
      final data = ref.read(statsProvider);
      // A scan that ended after the last tick read samples newer than it.
      final scanned = data.scannedAt;
      final now = scanned != null && scanned.isAfter(tick) ? scanned : tick;
      return ref.read(statsSummarizerProvider)(SummaryInput(data, view, now));
    });

/// What a forecast can use: samples from the last [recentSpan] before
/// the scan ended (`limitForecast` looks 30 minutes back from now; scans
/// come every 5 minutes).
const recentSpan = Duration(hours: 1);

List<UsageSample> recentSamples(StatsData data) {
  final end = data.scannedAt;
  if (end == null) return data.samples;
  final from = end.toUtc().subtract(recentSpan);
  return [
    for (final x in data.samples)
      if (!x.time.isBefore(from)) x,
  ];
}

/// [recentSamples], worked out once per data version.
final _recentSamplesProvider = Provider.autoDispose<List<UsageSample>>((ref) {
  ref.watch(statsProvider.select((d) => d.version));
  return recentSamples(ref.read(statsProvider));
});

/// When [provider]'s limit would run out at its current pace (see
/// `limitForecast`), worked out on each clock tick: it depends on the
/// time, but only reads the recent samples, which is cheap.
final statsForecastProvider = Provider.autoDispose
    .family<Forecast?, ProviderId>((ref, provider) {
      final samples = ref.watch(_recentSamplesProvider);
      final now = ref.watch(nowProvider);
      return limitForecast(samples, provider, now);
    });
