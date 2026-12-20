import 'dart:async';
import 'dart:collection';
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

/// The shortest retry after a transient failure (see
/// [transientRetryDelay]).
const transientRetryFloor = Duration(seconds: 20);

/// How long values stay "current" after a transient failure:
/// `max(3 x interval, 5 min)` from their own `fetchedAt`.
Duration graceFor(Duration interval) {
  final three = interval * 3;
  const least = Duration(minutes: 5);
  return three > least ? three : least;
}

/// The wait before retrying after the [attempt]th transient failure in a
/// row (1 = the first): a positive [retryAfter] as given (never under
/// [floor]); otherwise `floor x 2^(attempt-1)` plus up to as much again at
/// random (20-40 s, 40-80 s, ...), capped at [interval] but never under
/// [floor].
Duration transientRetryDelay({
  required int attempt,
  required Duration interval,
  Duration? retryAfter,
  required math.Random random,
  Duration floor = transientRetryFloor,
}) {
  if (retryAfter != null && retryAfter > Duration.zero) {
    return retryAfter > floor ? retryAfter : floor;
  }
  final base = floor * math.pow(2, math.min(math.max(attempt, 1) - 1, 20));
  final d = base + base * random.nextDouble();
  final capped = d > interval ? interval : d;
  return capped < floor ? floor : capped;
}

/// One finished collection, for the diagnostics (memory only).
class PollEvent {
  const PollEvent({
    required this.at,
    required this.provider,
    required this.took,
    this.failure,
    this.httpStatus,
  });

  /// When it finished (UTC).
  final DateTime at;
  final ProviderId provider;
  final Duration took;

  /// Null for a success.
  final FailureReason? failure;
  final int? httpStatus;
}

/// What the poller knows of one provider's collections.
class ProviderDiagnostics {
  const ProviderDiagnostics({
    this.lastAttemptAt,
    this.lastDuration,
    this.lastSuccessAt,
    this.failures = 0,
    this.failure,
    this.httpStatus,
    this.nextAttemptIn,
    this.coolingDown = false,
  });

  /// When the latest collection finished (UTC).
  final DateTime? lastAttemptAt;
  final Duration? lastDuration;

  /// When the latest successful collection finished (UTC).
  final DateTime? lastSuccessAt;

  /// Failures in a row.
  final int failures;

  /// The latest collection's failure; null after a success.
  final FailureReason? failure;
  final int? httpStatus;

  /// See [UsagePoller.nextAttemptIn].
  final Duration? nextAttemptIn;
  final bool coolingDown;
}

/// Runs the collectors on an interval and publishes their snapshots.
class UsagePoller {
  final Map<ProviderId, UsageCollector> _collectors;
  final Duration collectTimeout;
  final DateTime Function() _clock;
  Duration _interval;

  /// Monotonic time for scheduling and backoff, so that setting the system
  /// clock back does not stall polling. [_clock] is only used for
  /// `fetchedAt`. Injectable for tests ([monotonic]).
  final Duration Function() _elapsed;

  final Map<ProviderId, ProviderSnapshot> _current;
  final Set<ProviderId> _enabled;
  final Map<ProviderId, Future<void>> _inFlight = {};
  final Map<ProviderId, int> _failures = {};
  final Map<ProviderId, Duration> _lastDone = {};

  /// Transient failures in a row, and when (monotonic) such a provider is
  /// tried again; [_cooldownUntil] only for a rate limit, which a manual
  /// refresh also waits for.
  final Map<ProviderId, int> _transient = {};
  final Map<ProviderId, Duration> _retryAt = {};
  final Map<ProviderId, Duration> _cooldownUntil = {};
  final math.Random _random;

  /// Wall-clock times (UTC) of the latest attempt and success, and how long
  /// the latest attempt took.
  final Map<ProviderId, DateTime> _attemptAt = {};
  final Map<ProviderId, DateTime> _successAt = {};

  /// Monotonic time of the last success of this session: grace is
  /// measured from it, so restored values and clock changes get none.
  final Map<ProviderId, Duration> _successMono = {};
  final Map<ProviderId, Duration> _took = {};
  final _events = Queue<PollEvent>();

  /// How many [events] are kept.
  static const maxEvents = 100;

  /// The least wait after a transient failure (tests shorten it).
  final Duration retryFloor;

  /// Bumped when a provider is disabled, so a fetch started before that is
  /// never adopted after it is enabled again.
  final Map<ProviderId, int> _generation = {};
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
    math.Random? random,
    this.retryFloor = transientRetryFloor,
    Duration Function()? monotonic,
  }) : _collectors = {for (final c in collectors) c.id: c},
       _clock = clock ?? DateTime.now,
       _elapsed = monotonic ?? _stopwatchElapsed(),
       _random = random ?? math.Random(),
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
  /// is not started again; concurrent calls share the in-flight work. A
  /// provider cooling down after a rate limit ([coolingDown]) is skipped:
  /// it is asked when the cooldown ends.
  Future<void> refreshNow() => Future.wait([
    for (final id in _enabledIds())
      if (!coolingDown(id)) _collectOne(id),
  ]);

  /// Collects [id] now (a manual retry: its backoff does not apply, a rate
  /// limit cooldown does). Shares a collection of [id] already in flight,
  /// also one a [refreshNow] started; does nothing for a provider that is
  /// not enabled.
  Future<void> refreshOne(ProviderId id) =>
      _enabled.contains(id) && !coolingDown(id)
      ? _collectOne(id)
      : Future<void>.value();

  /// True while [id] waits out a rate limit: no request is sent before
  /// [nextAttemptIn] has passed, not even for a manual refresh.
  bool coolingDown(ProviderId id) {
    final until = _cooldownUntil[id];
    return until != null && _elapsed() < until;
  }

  /// The latest collections, oldest first (at most [maxEvents]; memory
  /// only, never written).
  List<PollEvent> get events => List.unmodifiable(_events);

  ProviderDiagnostics diagnostics(ProviderId id) {
    final snap = _current[id];
    final attempted = _attemptAt[id];
    return ProviderDiagnostics(
      lastAttemptAt: attempted,
      lastDuration: _took[id],
      lastSuccessAt: _successAt[id],
      failures: _failures[id] ?? 0,
      failure: attempted == null || snap?.status == SnapshotStatus.ok
          ? null
          : snap?.failure ?? FailureReason.unknown,
      httpStatus: attempted == null ? null : snap?.httpStatus,
      nextAttemptIn: nextAttemptIn(id),
      coolingDown: coolingDown(id),
    );
  }

  /// How long until [id] is collected again; null while it is being
  /// collected, before its first result, or when polling is stopped.
  Duration? nextAttemptIn(ProviderId id) {
    if (!_running || _inFlight.containsKey(id) || !_enabled.contains(id)) {
      return null;
    }
    final due = _nextDue(id);
    if (due == null) return null;
    final left = due - _elapsed();
    return left.isNegative ? Duration.zero : left;
  }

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
      _generation[id] = (_generation[id] ?? 0) + 1;
      // The old fetch keeps running but its result is dropped; a later
      // enable starts a new one instead of sharing it.
      _inFlight.remove(id);
      _current.remove(id);
      _forgetTiming(id);
      _emit();
      _schedule();
    }
  }

  void _forgetTiming(ProviderId id) {
    _attemptAt.remove(id);
    _successAt.remove(id);
    _successMono.remove(id);
    _took.remove(id);
    _failures.remove(id);
    _lastDone.remove(id);
    _transient.remove(id);
    _retryAt.remove(id);
    _cooldownUntil.remove(id);
  }

  /// Forgets everything of [id] (its value, failures and backoff; a fetch
  /// in flight is dropped like on [setEnabled] false) and, when it is
  /// enabled and polling runs, collects it at once. For a changed
  /// credential: nothing of the old one is shown or waited for.
  void reset(ProviderId id) {
    if (!_collectors.containsKey(id)) return;
    _generation[id] = (_generation[id] ?? 0) + 1;
    _inFlight.remove(id);
    _current.remove(id);
    _forgetTiming(id);
    _emit();
    if (_running && _enabled.contains(id)) {
      unawaited(_collectOne(id));
    } else {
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
    late final Future<void> f;
    f = _doCollect(id, _generation[id] ?? 0).whenComplete(() {
      if (identical(_inFlight[id], f)) _inFlight.remove(id);
      _schedule();
    });
    _inFlight[id] = f;
    return f;
  }

  Future<void> _doCollect(ProviderId id, int generation) async {
    final collector = _collectors[id]!;
    final previous = _current[id];
    final started = _elapsed();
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
              failure: FailureReason.timeout,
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
    // Disabled while in flight (and maybe enabled again since).
    if (!_enabled.contains(id) || (_generation[id] ?? 0) != generation) {
      return;
    }
    final done = _elapsed();
    _lastDone[id] = done;
    final at = _clock().toUtc();
    final took = done - started;
    _attemptAt[id] = at;
    _took[id] = took;
    if (snap.status == SnapshotStatus.ok) {
      _successAt[id] = at;
      _successMono[id] = done;
    }
    _events.addLast(
      PollEvent(
        at: at,
        provider: id,
        took: took,
        failure: snap.status == SnapshotStatus.ok
            ? null
            : snap.failure ?? FailureReason.unknown,
        httpStatus: snap.httpStatus,
      ),
    );
    while (_events.length > maxEvents) {
      _events.removeFirst();
    }
    _retryAt.remove(id);
    _cooldownUntil.remove(id);
    final failure = snap.failure;
    if (snap.status == SnapshotStatus.ok) {
      _failures[id] = 0;
      _transient.remove(id);
    } else {
      _failures[id] = (_failures[id] ?? 0) + 1;
      if (failure != null && failure.transient) {
        final n = (_transient[id] ?? 0) + 1;
        _transient[id] = n;
        final wait = transientRetryDelay(
          attempt: n,
          interval: _interval,
          retryAfter: snap.retryAfter,
          random: _random,
          floor: retryFloor,
        );
        _retryAt[id] = done + wait;
        if (failure == FailureReason.rateLimited) {
          _cooldownUntil[id] = done + wait;
        }
        // Values of this session's last success stay current for a while
        // after it (monotonic); restored values never do.
        final since = _successMono[id];
        final left = since == null
            ? Duration.zero
            : graceFor(_interval) - (done - since);
        if (snap.hasValues && !snap.cached && left > Duration.zero) {
          snap = snap.copyWith(graceUntil: at.add(left));
        }
      } else {
        _transient.remove(id);
      }
    }
    _current[id] = snap;
    _emit();
  }

  /// Monotonic time at which [id] is due; null when it never finished.
  /// After a transient failure its own short retry, else the interval with
  /// the backoff of [backoffDelay].
  Duration? _nextDue(ProviderId id) {
    final retry = _retryAt[id];
    if (retry != null) return retry;
    final last = _lastDone[id];
    if (last == null) return null;
    return last + backoffDelay(_interval, _failures[id] ?? 0);
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (!_running) return;
    final now = _elapsed();
    Duration? earliest;
    for (final id in _enabledIds()) {
      if (_inFlight.containsKey(id)) continue;
      final due = _nextDue(id) ?? now;
      if (earliest == null || due < earliest) earliest = due;
    }
    if (earliest == null) return;
    final delay = earliest - now;
    _timer = Timer(delay.isNegative ? Duration.zero : delay, _tick);
  }

  void _tick() {
    _timer = null;
    if (!_running) return;
    final now = _elapsed();
    for (final id in _enabledIds()) {
      if (_inFlight.containsKey(id)) continue;
      final due = _nextDue(id);
      if (due == null || due <= now) unawaited(_collectOne(id));
    }
    // Providers not started now (or not in flight) get their own timer, so
    // one slow collector never delays the others.
    _schedule();
  }

  void _emit() {
    if (!_controller.isClosed) _controller.add(current);
  }
}

/// Elapsed time of a stopwatch started now.
Duration Function() _stopwatchElapsed() {
  final w = Stopwatch()..start();
  return () => w.elapsed;
}
