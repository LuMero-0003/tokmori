import 'models.dart';
import 'usage_poller.dart';

/// Decides when the sync payload is uploaded; it uploads nothing itself.
/// The owner feeds it every snapshot map ([onSnapshots]), waits [dueIn],
/// and reports each upload ([started], then [succeeded] or [failed]).
///
/// Reasons for an upload:
/// - an answer of this run has other values than the last upload
///   (`fetchedAt` alone is no change),
/// - a service was turned off,
/// - [heartbeat] passed since the last upload of this run, so the phone
///   can tell a quiet PC from one that is off.
/// A failed collection or values restored from the last run are none.
class UploadPolicy {
  /// [monotonic] is elapsed time that a clock change does not move.
  UploadPolicy({Duration Function()? monotonic})
    : _elapsed = monotonic ?? _stopwatch();

  static const heartbeat = Duration(minutes: 15);
  static const minGap = Duration(seconds: 60);

  /// A change waits this long for the other services, which are asked at
  /// the same time, so one round of answers is one upload.
  static const settle = Duration(seconds: 10);

  /// The same reset time is reported a little apart by each answer.
  static const _resetTolerance = Duration(minutes: 1);

  final Duration Function() _elapsed;

  Set<ProviderId> _seen = const {};

  /// The latest answered values, and those of the last upload that worked.
  final Map<ProviderId, ProviderSnapshot> _values = {};
  Map<ProviderId, ProviderSnapshot> _uploaded = const {};
  Map<ProviderId, ProviderSnapshot> _uploading = const {};

  /// A service was turned off since the last upload.
  bool _dropped = false;

  /// Since when there is something to upload.
  Duration? _changedAt;
  Duration? _startedAt;
  Duration? _uploadedAt;
  bool _running = false;
  int _failures = 0;

  /// [snaps]: every enabled service that has a snapshot.
  void onSnapshots(Map<ProviderId, ProviderSnapshot> snaps) {
    if (_seen.any((id) => !snaps.containsKey(id))) _dropped = true;
    // DeepSeek is never part of the payload.
    _seen = snaps.keys.toSet()..remove(ProviderId.deepseek);
    _values.removeWhere((id, _) => !snaps.containsKey(id));
    for (final e in snaps.entries) {
      final s = e.value;
      if (s.status != SnapshotStatus.ok || s.cached || s.windows.isEmpty) {
        continue;
      }
      _values[e.key] = s;
    }
    _noteChange();
  }

  void _noteChange() {
    if (!_dropped && _same(_values, _uploaded)) {
      _changedAt = null;
    } else {
      _changedAt ??= _elapsed();
    }
  }

  /// How long until an upload is due (zero: now); null while one runs or
  /// when there is no reason for one.
  Duration? get dueIn {
    if (_running) return null;
    final changed = _changedAt;
    final uploaded = _uploadedAt;
    var due = changed == null
        ? (uploaded == null ? null : uploaded + heartbeat)
        : changed + settle;
    if (due == null) return null;
    if (uploaded != null && uploaded + heartbeat < due) {
      due = uploaded + heartbeat;
    }
    final last = _startedAt;
    if (last != null) {
      final next = last + backoffDelay(minGap, _failures);
      if (next > due) due = next;
    }
    final left = due - _elapsed();
    return left.isNegative ? Duration.zero : left;
  }

  void started() {
    _running = true;
    _startedAt = _elapsed();
    _uploading = {..._values};
    _dropped = false;
  }

  void succeeded() {
    _running = false;
    _failures = 0;
    _uploadedAt = _startedAt;
    _uploaded = _uploading;
    // What changed meanwhile has waited long enough already.
    _changedAt = _dropped || !_same(_values, _uploaded) ? _startedAt : null;
  }

  void failed() {
    _running = false;
    _failures++;
    // Still not uploaded, whatever the reason was.
    _changedAt ??= _startedAt;
    _dropped = true;
  }

  /// The user asked to try again: the backoff ends, [minGap] stays.
  void retrySoon() => _failures = 0;

  static bool _same(
    Map<ProviderId, ProviderSnapshot> a,
    Map<ProviderId, ProviderSnapshot> b,
  ) =>
      a.length == b.length &&
      a.entries.every((e) {
        final o = b[e.key];
        return o != null && _sameValues(e.value, o);
      });

  static bool _sameValues(ProviderSnapshot a, ProviderSnapshot b) {
    if (a.plan != b.plan || a.windows.length != b.windows.length) return false;
    for (var i = 0; i < a.windows.length; i++) {
      final x = a.windows[i], y = b.windows[i];
      final rx = x.resetAt, ry = y.resetAt;
      if (x.id != y.id ||
          x.usedPercent != y.usedPercent ||
          x.duration != y.duration ||
          (rx == null) != (ry == null) ||
          rx != null && rx.difference(ry!).abs() > _resetTolerance) {
        return false;
      }
    }
    return true;
  }
}

Duration Function() _stopwatch() {
  final w = Stopwatch()..start();
  return () => w.elapsed;
}
