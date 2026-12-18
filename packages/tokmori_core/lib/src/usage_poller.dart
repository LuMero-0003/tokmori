import 'dart:async';
import 'dart:math' as math;

import 'collectors/collector.dart';
import 'models.dart';

const _maxBackoff = Duration(minutes: 30);
const _msgFailed = '사용량을 가져오지 못했어요';

/// `min(interval * 2^failures, 30 min)`, never shorter than [interval].
Duration backoffDelay(Duration interval, int failures) {
  if (failures <= 0) return interval;
  final cap = interval > _maxBackoff ? interval : _maxBackoff;
  final d = interval * math.pow(2, math.min(failures, 20)).toInt();
  return d > cap ? cap : d;
}

/// Runs the collectors on an interval and publishes their snapshots.
class UsagePoller {
  final Map<ProviderId, UsageCollector> _collectors;
  final Duration collectTimeout;
  final DateTime Function() _clock;
  Duration _interval;

  final Map<ProviderId, ProviderSnapshot> _current;
  final Set<ProviderId> _enabled;
  final Map<ProviderId, Future<void>> _inFlight = {};
  final Map<ProviderId, int> _failures = {};
  final Map<ProviderId, DateTime> _lastDone = {};
  final _controller =
      StreamController<Map<ProviderId, ProviderSnapshot>>.broadcast();
  Timer? _timer;
  bool _running = false;

  /// `interval` is the normal poll interval (default 5 minutes).
  /// [collectTimeout] is a safety net on top of each collector's own
  /// timeouts; a collector that exceeds it is reported as stale.
  UsagePoller({
    required List<UsageCollector> collectors,
    this._interval = const Duration(minutes: 5),
    Map<ProviderId, ProviderSnapshot>? initial,
    this.collectTimeout = const Duration(minutes: 3),
    DateTime Function()? clock,
  }) : _collectors = {for (final c in collectors) c.id: c},
       _clock = clock ?? DateTime.now,
       _current = {...?initial},
       _enabled = {for (final c in collectors) c.id};

  /// Broadcast; emits the full map after each provider finishes.
  Stream<Map<ProviderId, ProviderSnapshot>> get stream => _controller.stream;

  Map<ProviderId, ProviderSnapshot> get current => Map.unmodifiable({
    for (final e in _current.entries)
      if (_enabled.contains(e.key)) e.key: e.value,
  });

  Duration get interval => _interval;

  set interval(Duration d) {
    _interval = d;
    _schedule();
  }

  /// Collects every enabled provider now. A provider already being collected
  /// is not started again; concurrent calls share the in-flight work.
  Future<void> refreshNow() =>
      Future.wait([for (final id in _enabledIds()) _collectOne(id)]);

  /// Collects immediately, then on the interval (with per-provider backoff).
  void start() {
    if (_running) return;
    _running = true;
    unawaited(refreshNow());
    _schedule();
  }

  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  void setEnabled(ProviderId id, bool enabled) {
    if (enabled) {
      if (!_collectors.containsKey(id) || !_enabled.add(id)) return;
      _emit();
      if (_running) unawaited(_collectOne(id));
    } else {
      if (!_enabled.remove(id)) return;
      _current.remove(id);
      _failures.remove(id);
      _lastDone.remove(id);
      _emit();
      _schedule();
    }
  }

  /// Closes the stream. The poller cannot be used afterwards.
  Future<void> dispose() async {
    stop();
    await _controller.close();
  }

  Iterable<ProviderId> _enabledIds() =>
      ProviderId.values.where((id) => _enabled.contains(id));

  Future<void> _collectOne(ProviderId id) {
    final existing = _inFlight[id];
    if (existing != null) return existing;
    final f = _doCollect(id).whenComplete(() {
      _inFlight.remove(id);
      _schedule();
    });
    _inFlight[id] = f;
    return f;
  }

  Future<void> _doCollect(ProviderId id) async {
    final collector = _collectors[id]!;
    final previous = _current[id];
    ProviderSnapshot snap;
    try {
      // `.then` re-wraps the future so its runtime type is exactly
      // Future<ProviderSnapshot>; a `Future<Never>` from `async => throw`
      // would reject the onTimeout callback and leave its error unhandled.
      snap = await collector
          .collect(previous: previous)
          .then<ProviderSnapshot>((s) => s)
          .timeout(
            collectTimeout,
            onTimeout: () => staleFrom(
              id,
              previous,
              SnapshotStatus.stale,
              _msgFailed,
              _clock().toUtc(),
            ),
          );
    } on Object {
      snap = staleFrom(
        id,
        previous,
        SnapshotStatus.error,
        _msgFailed,
        _clock().toUtc(),
      );
    }
    if (!_enabled.contains(id)) return; // disabled while in flight
    _current[id] = snap;
    _lastDone[id] = _clock();
    if (snap.status == SnapshotStatus.ok) {
      _failures[id] = 0;
    } else {
      _failures[id] = (_failures[id] ?? 0) + 1;
    }
    _emit();
  }

  DateTime? _nextDue(ProviderId id) {
    final last = _lastDone[id];
    if (last == null) return null;
    return last.add(backoffDelay(_interval, _failures[id] ?? 0));
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (!_running) return;
    DateTime? earliest;
    for (final id in _enabledIds()) {
      if (_inFlight.containsKey(id)) continue;
      final due = _nextDue(id) ?? _clock();
      if (earliest == null || due.isBefore(earliest)) earliest = due;
    }
    if (earliest == null) return;
    final delay = earliest.difference(_clock());
    _timer = Timer(delay.isNegative ? Duration.zero : delay, _tick);
  }

  void _tick() {
    _timer = null;
    if (!_running) return;
    final now = _clock();
    var started = false;
    for (final id in _enabledIds()) {
      if (_inFlight.containsKey(id)) continue;
      final due = _nextDue(id);
      if (due == null || !due.isAfter(now)) {
        unawaited(_collectOne(id));
        started = true;
      }
    }
    if (!started) _schedule();
  }

  void _emit() {
    if (!_controller.isClosed) _controller.add(current);
  }
}
