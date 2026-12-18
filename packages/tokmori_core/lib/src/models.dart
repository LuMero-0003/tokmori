enum ProviderId { claude, codex, antigravity }

enum SnapshotStatus { ok, stale, needsLogin, notInstalled, error }

enum MoriStage { calm, puffed, bursting, asleep }

enum UsageLevel { low, mid, high, stale }

const Object _unset = Object();

/// One quota window of a provider, e.g. the 5 hour or the weekly limit.
class UsageWindow {
  /// "5h", "7d", "7d:fable", "weekly". Ids containing `:` are scoped
  /// (per model or group) windows.
  final String id;

  /// Korean label: "5시간", "주간", "주간 · Fable".
  final String label;

  /// Window length; null if unknown.
  final Duration? duration;

  /// Clamped to 0..100.
  final double usedPercent;

  /// UTC.
  final DateTime? resetAt;

  UsageWindow({
    required this.id,
    required this.label,
    this.duration,
    required double usedPercent,
    DateTime? resetAt,
  }) : usedPercent = usedPercent.clamp(0.0, 100.0).toDouble(),
       resetAt = resetAt?.toUtc();

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    if (duration != null) 'durationSeconds': duration!.inSeconds,
    'usedPercent': usedPercent,
    if (resetAt != null) 'resetAt': resetAt!.toIso8601String(),
  };

  /// Throws [FormatException] when required keys are missing or mistyped.
  factory UsageWindow.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final label = json['label'];
    final pct = json['usedPercent'];
    final secs = json['durationSeconds'];
    final reset = json['resetAt'];
    if (id is! String || label is! String || pct is! num) {
      throw const FormatException('Invalid UsageWindow JSON');
    }
    return UsageWindow(
      id: id,
      label: label,
      duration: secs is int ? Duration(seconds: secs) : null,
      usedPercent: pct.toDouble(),
      resetAt: reset is String ? DateTime.parse(reset) : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is UsageWindow &&
      other.id == id &&
      other.label == label &&
      other.duration == duration &&
      other.usedPercent == usedPercent &&
      other.resetAt == resetAt;

  @override
  int get hashCode => Object.hash(id, label, duration, usedPercent, resetAt);

  @override
  String toString() => 'UsageWindow($id, $usedPercent%, resetAt: $resetAt)';
}

/// A plan change the provider has scheduled, e.g. a downgrade at the next
/// billing date.
class PlanChange {
  /// Plan id as in [ProviderSnapshot.plan] (see `planDisplayName`).
  final String plan;

  /// UTC; null when the provider does not say when.
  final DateTime? effectiveAt;

  PlanChange({required this.plan, DateTime? effectiveAt})
    : effectiveAt = effectiveAt?.toUtc();

  Map<String, dynamic> toJson() => {
    'plan': plan,
    if (effectiveAt != null) 'effectiveAt': effectiveAt!.toIso8601String(),
  };

  /// Null when [json] is not a readable plan change.
  static PlanChange? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final plan = json['plan'];
    final at = json['effectiveAt'];
    if (plan is! String || plan.isEmpty) return null;
    return PlanChange(
      plan: plan,
      effectiveAt: at is String ? DateTime.tryParse(at) : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PlanChange &&
      other.plan == plan &&
      other.effectiveAt == effectiveAt;

  @override
  int get hashCode => Object.hash(plan, effectiveAt);

  @override
  String toString() => 'PlanChange($plan, $effectiveAt)';
}

/// The latest known state of one provider.
class ProviderSnapshot {
  final ProviderId provider;

  /// Plan id from the provider ("pro", "max_5x", "plus"); see
  /// `planDisplayName`.
  final String? plan;

  /// A scheduled plan change, when the provider reports one.
  final PlanChange? planChange;
  final List<UsageWindow> windows;

  /// UTC, time of the last successful fetch.
  final DateTime fetchedAt;
  final SnapshotStatus status;

  /// Korean hint for the user.
  final String? message;

  ProviderSnapshot({
    required this.provider,
    this.plan,
    this.planChange,
    required List<UsageWindow> windows,
    required DateTime fetchedAt,
    required this.status,
    this.message,
  }) : windows = List.unmodifiable(windows),
       fetchedAt = fetchedAt.toUtc();

  /// Pass `null` explicitly to clear [plan], [planChange] or [message].
  ProviderSnapshot copyWith({
    ProviderId? provider,
    Object? plan = _unset,
    Object? planChange = _unset,
    List<UsageWindow>? windows,
    DateTime? fetchedAt,
    SnapshotStatus? status,
    Object? message = _unset,
  }) => ProviderSnapshot(
    provider: provider ?? this.provider,
    plan: identical(plan, _unset) ? this.plan : plan as String?,
    planChange: identical(planChange, _unset)
        ? this.planChange
        : planChange as PlanChange?,
    windows: windows ?? this.windows,
    fetchedAt: fetchedAt ?? this.fetchedAt,
    status: status ?? this.status,
    message: identical(message, _unset) ? this.message : message as String?,
  );

  Map<String, dynamic> toJson() => {
    'provider': provider.name,
    if (plan != null) 'plan': plan,
    if (planChange != null) 'planChange': planChange!.toJson(),
    'windows': [for (final w in windows) w.toJson()],
    'fetchedAt': fetchedAt.toIso8601String(),
    'status': status.name,
    if (message != null) 'message': message,
  };

  /// Throws [FormatException] when required keys are missing or mistyped.
  factory ProviderSnapshot.fromJson(Map<String, dynamic> json) {
    final provider = ProviderId.values.asNameMap()[json['provider']];
    final status = SnapshotStatus.values.asNameMap()[json['status']];
    final windows = json['windows'];
    final fetchedAt = json['fetchedAt'];
    final plan = json['plan'];
    final message = json['message'];
    if (provider == null ||
        status == null ||
        windows is! List ||
        fetchedAt is! String) {
      throw const FormatException('Invalid ProviderSnapshot JSON');
    }
    return ProviderSnapshot(
      provider: provider,
      plan: plan is String ? plan : null,
      planChange: PlanChange.tryFromJson(json['planChange']),
      windows: [
        for (final w in windows)
          if (w is Map<String, dynamic>)
            UsageWindow.fromJson(w)
          else
            throw const FormatException('Invalid UsageWindow JSON'),
      ],
      fetchedAt: DateTime.parse(fetchedAt),
      status: status,
      message: message is String ? message : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProviderSnapshot &&
      other.provider == provider &&
      other.plan == plan &&
      other.planChange == planChange &&
      _listEquals(other.windows, windows) &&
      other.fetchedAt == fetchedAt &&
      other.status == status &&
      other.message == message;

  @override
  int get hashCode => Object.hash(
    provider,
    plan,
    planChange,
    Object.hashAll(windows),
    fetchedAt,
    status,
    message,
  );

  @override
  String toString() =>
      'ProviderSnapshot(${provider.name}, ${status.name}, plan: $plan, '
      'windows: $windows, fetchedAt: $fetchedAt)';
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
