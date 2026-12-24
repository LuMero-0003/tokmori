import 'models.dart';
import 'safe_values.dart' show readTime;
import 'sync_payload.dart';
import 'usage_poller.dart';

/// What the policy has to remember across a restart.
class UploadRecord {
  const UploadRecord({this.payload, this.triedAt, this.failures = 0});

  /// The last payload that went up; its `uploadedAt` is when.
  final SyncPayload? payload;

  /// UTC, when the last upload was started.
  final DateTime? triedAt;

  /// Uploads that failed since the last one that worked.
  final int failures;

  Map<String, Object> toJson() => {
    'payload': ?payload?.encode(),
    'triedAt': ?triedAt?.toUtc().toIso8601String(),
    'failures': failures,
  };

  /// Null when [json] is not what [toJson] wrote (as read at [now]).
  static UploadRecord? fromJson(Object? json, {required DateTime now}) {
    if (json is! Map<String, dynamic>) return null;
    final text = json['payload'];
    final tried = json['triedAt'];
    final failures = json['failures'];
    if (failures is! int || failures < 0) return null;
    final triedAt = readTime(tried);
    if (tried != null && triedAt == null) return null;
    SyncPayload? payload;
    if (text != null) {
      if (text is! String) return null;
      final read = decodeSyncPayload(text, now: now);
      if (read is! SyncPayloadRead) return null;
      payload = read.payload;
    }
    return UploadRecord(payload: payload, triedAt: triedAt, failures: failures);
  }
}

/// Decides when the sync payload is uploaded and what is in it; it uploads
/// nothing itself. The owner feeds it every snapshot map ([onSnapshots]),
/// waits [dueIn], sends what [start] gives and reports back ([succeeded] or
/// [failed]).
///
/// Every decision compares the services' canonical values with the payload
/// that really went up last. Reasons for an upload:
/// - a service has other values (`fetchedAt` alone is no change), or works
///   again after the payload said it did not,
/// - a service in the payload was turned off,
/// - [heartbeat] passed since the last upload, so the phone can tell a
///   quiet PC from one that is off.
/// A failed collection or values restored from the last run are none, and
/// a run without any answer uploads only a removal.
class UploadPolicy {
  /// [monotonic] is elapsed time that a clock change does not move. [last]
  /// is the [record] of an earlier run, read at [now].
  UploadPolicy({
    Duration Function()? monotonic,
    UploadRecord last = const UploadRecord(),
    DateTime? now,
  }) : _elapsed = monotonic ?? _stopwatch(),
       _uploaded = last.payload,
       _triedAt = last.triedAt,
       _failures = last.failures {
    Duration? since(DateTime? t) {
      if (t == null || now == null) return null;
      final ago = now.difference(t);
      return _elapsed() - (ago.isNegative ? Duration.zero : ago);
    }

    _uploadedAt = since(_uploaded?.uploadedAt);
    _startedAt = since(_triedAt);
  }

  static const heartbeat = Duration(minutes: 15);
  static const minGap = Duration(seconds: 60);

  /// A change waits this long for the other services, which are asked at
  /// the same time, so one round of answers is one upload.
  static const settle = Duration(seconds: 10);

  /// The same reset time is reported a little apart by each answer.
  static const _resetTolerance = Duration(minutes: 1);

  final Duration Function() _elapsed;

  List<ProviderSnapshot> _snaps = const [];
  Set<ProviderId> _enabled = const {};

  /// A service answered in this run.
  bool _live = false;

  SyncPayload? _uploaded;
  SyncPayload? _uploading;
  DateTime? _triedAt;

  /// Since when there is something to upload.
  Duration? _changedAt;
  Duration? _startedAt;
  Duration? _uploadedAt;
  int _failures;

  UploadRecord get record =>
      UploadRecord(payload: _uploaded, triedAt: _triedAt, failures: _failures);

  /// [snaps]: the services that have a snapshot; [enabled]: all that are
  /// turned on, also those that have none yet.
  void onSnapshots(
    Map<ProviderId, ProviderSnapshot> snaps, {
    required Set<ProviderId> enabled,
  }) {
    // DeepSeek is never part of the payload.
    _enabled = {...enabled}..remove(ProviderId.deepseek);
    _snaps = [
      for (final s in snaps.values)
        if (_enabled.contains(s.provider)) s,
    ];
    _live = _live || _snaps.any(_answered);
    if (!_changed) {
      _changedAt = null;
    } else {
      _changedAt ??= _elapsed();
    }
  }

  static bool _answered(ProviderSnapshot s) =>
      s.status == SnapshotStatus.ok && !s.cached && s.windows.isNotEmpty;

  bool get _changed {
    final uploaded = _uploaded?.providers ?? const {};
    if (uploaded.keys.any((id) => !_enabled.contains(id))) return true;
    return _live &&
        _snaps.any((s) {
          final was = uploaded[s.provider];
          // Only plan and windows are compared: they do not depend on the
          // time given.
          final entry = SyncPayload.of([
            s,
          ], uploadedAt: s.fetchedAt).providers[s.provider]!;
          if (entry.windows.isEmpty) return false;
          return was == null ||
              !_sameValues(entry, was) ||
              _answered(s) && was.status != SyncStatus.ok;
        });
  }

  /// How long until an upload is due (zero: now); null while one runs or
  /// when there is no reason for one.
  Duration? get dueIn {
    if (_uploading != null) return null;
    final changed = _changedAt;
    final uploaded = _uploadedAt;
    final beat = uploaded != null && (_live || _enabled.isEmpty)
        ? uploaded + heartbeat
        : null;
    var due = changed == null ? beat : changed + settle;
    if (due == null) return null;
    if (beat != null && beat < due) due = beat;
    final last = _startedAt;
    if (last != null) {
      final next = last + backoffDelay(minGap, _failures);
      if (next > due) due = next;
    }
    final left = due - _elapsed();
    return left.isNegative ? Duration.zero : left;
  }

  /// The payload to send at [now]; what is reported next is about it.
  SyncPayload start(DateTime now) {
    _startedAt = _elapsed();
    _triedAt = now.toUtc();
    return _uploading = SyncPayload.of(_snaps, uploadedAt: now);
  }

  void succeeded() {
    _uploaded = _uploading;
    _uploading = null;
    _failures = 0;
    _uploadedAt = _startedAt;
    // What changed meanwhile has waited long enough already.
    _changedAt = _changed ? _startedAt : null;
  }

  void failed() {
    _uploading = null;
    _failures++;
  }

  /// The user asked to try again: the backoff ends, [minGap] stays.
  void retrySoon() => _failures = 0;

  static bool _sameValues(SyncEntry a, SyncEntry b) {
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
