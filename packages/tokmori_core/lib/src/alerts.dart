import 'models.dart';

enum AlertKind { threshold, reset }

class AlertEvent {
  final AlertKind kind;
  final ProviderId provider;
  final UsageWindow window;

  /// Set for [AlertKind.threshold], null for [AlertKind.reset].
  final int? threshold;

  const AlertEvent({
    required this.kind,
    required this.provider,
    required this.window,
    this.threshold,
  });

  @override
  String toString() =>
      'AlertEvent(${kind.name}, ${provider.name}, ${window.id}, $threshold)';
}

class _Entry {
  final Set<int> fired;
  double percent;
  DateTime? resetAt;
  _Entry(this.fired, this.percent, this.resetAt);

  _Entry copy() => _Entry({...fired}, percent, resetAt);

  Map<String, dynamic> toJson() => {
    'fired': (fired.toList()..sort()),
    'percent': percent,
    if (resetAt != null) 'resetAt': resetAt!.toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is _Entry &&
      other.percent == percent &&
      other.resetAt == resetAt &&
      other.fired.length == fired.length &&
      other.fired.containsAll(fired);

  @override
  int get hashCode =>
      Object.hash(percent, resetAt, Object.hashAllUnordered(fired));
}

/// What the evaluator remembers per `"provider|windowId"`: thresholds fired
/// in the current reset cycle, last percent and the last known resetAt
/// (kept when a response has none).
class AlertState {
  final Map<String, _Entry> _entries;

  AlertState() : _entries = {};
  AlertState._(this._entries);

  AlertState copy() =>
      AlertState._({for (final e in _entries.entries) e.key: e.value.copy()});

  Map<String, dynamic> toJson() => {
    'entries': {for (final e in _entries.entries) e.key: e.value.toJson()},
  };

  /// Tolerant: unreadable entries are dropped, never throws.
  factory AlertState.fromJson(Map<String, dynamic> json) {
    final entries = <String, _Entry>{};
    final raw = json['entries'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final key = e.key;
        final v = e.value;
        if (key is! String || v is! Map) continue;
        final percent = v['percent'];
        final fired = v['fired'];
        final reset = v['resetAt'];
        if (percent is! num || fired is! List) continue;
        entries[key] = _Entry(
          {
            for (final t in fired)
              if (t is int) t,
          },
          percent.toDouble(),
          reset is String ? DateTime.tryParse(reset)?.toUtc() : null,
        );
      }
    }
    return AlertState._(entries);
  }

  @override
  bool operator ==(Object other) {
    if (other is! AlertState || other._entries.length != _entries.length) {
      return false;
    }
    for (final e in _entries.entries) {
      if (other._entries[e.key] != e.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAllUnordered(
    _entries.entries.map((e) => Object.hash(e.key, e.value)),
  );
}

/// Slack when deciding whether the previously known `resetAt` has passed, so
/// that a little clock or source jitter does not hide a reset.
const _resetAtTolerance = Duration(minutes: 5);

/// Without a known previous `resetAt`, a drop of this many points starts a
/// new cycle.
const _percentDropForReset = 20.0;

/// With a passed `resetAt`, the percent must go down by at least this much,
/// so that rounding between data sources (the Claude CLI reports whole
/// percents) is not taken for a reset.
const _minDropAfterReset = 1.0;

class AlertEvaluator {
  final List<int> thresholds;
  final AlertState _state;

  AlertEvaluator({List<int> thresholds = const [80, 95], AlertState? state})
    : thresholds = (thresholds.toSet().toList()..sort()),
      _state = state?.copy() ?? AlertState();

  AlertState get state => _state;

  /// Only snapshots with status ok are evaluated. Returns events in a stable
  /// order (provider, then window order).
  ///
  /// A new reset cycle (spec §10) is recognised when the last known
  /// `resetAt` has passed at [now] and the percent went down, or, when no
  /// `resetAt` is known for the previous cycle, when the percent dropped by
  /// 20 points or more. A `resetAt` that changes before the known one has
  /// passed is a correction: it is stored, nothing fires. A response without
  /// `resetAt` keeps the last known one.
  List<AlertEvent> evaluate(
    Map<ProviderId, ProviderSnapshot> snapshots,
    DateTime now,
  ) {
    final nowUtc = now.toUtc();
    final events = <AlertEvent>[];
    for (final provider in ProviderId.values) {
      final snap = snapshots[provider];
      if (snap == null || snap.status != SnapshotStatus.ok) continue;
      for (final w in snap.windows) {
        final key = '${provider.name}|${w.id}';
        final pct = w.usedPercent;
        final resetAt = w.resetAt;
        var entry = _state._entries[key];
        var newCycle = false;

        if (entry == null) {
          entry = _Entry({}, pct, resetAt);
          _state._entries[key] = entry;
        } else {
          final prevReset = entry.resetAt;
          if (prevReset != null) {
            final passed = !nowUtc.isBefore(
              prevReset.subtract(_resetAtTolerance),
            );
            newCycle = passed && entry.percent - pct >= _minDropAfterReset;
          } else {
            newCycle = entry.percent - pct >= _percentDropForReset;
          }
          if (newCycle) {
            entry.fired.clear();
            if (entry.percent >= 50) {
              events.add(
                AlertEvent(
                  kind: AlertKind.reset,
                  provider: provider,
                  window: w,
                ),
              );
            }
          }
        }

        final crossed = [
          for (final t in thresholds)
            if (pct >= t && !entry.fired.contains(t)) t,
        ];
        if (crossed.isNotEmpty) {
          entry.fired.addAll(crossed);
          events.add(
            AlertEvent(
              kind: AlertKind.threshold,
              provider: provider,
              window: w,
              threshold: crossed.last,
            ),
          );
        }
        entry.percent = pct;
        if (resetAt != null) {
          entry.resetAt = resetAt;
        } else if (newCycle) {
          // The old resetAt belonged to the cycle that just ended.
          entry.resetAt = null;
        }
      }
    }
    return events;
  }
}
