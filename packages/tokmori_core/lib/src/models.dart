enum ProviderId { claude, codex, antigravity, deepseek, opencodeGo }

/// [rejected]: the provider refused the credentials (an API key answered
/// with 401).
enum SnapshotStatus { ok, stale, needsLogin, notInstalled, error, rejected }

/// Why the latest collection failed, kept apart from [SnapshotStatus]
/// (which says what the values are worth). Set by the collectors; the
/// app decides retries and wording from it, never from message text.
enum FailureReason {
  /// The provider answered 429.
  rateLimited,

  /// No connection (DNS, refused, reset).
  network,

  /// The request or the collection ran out of time.
  timeout,

  /// The provider answered 5xx.
  serverError,

  /// An answer that could not be read (bad JSON, no known window).
  badResponse,

  /// The sign-in or key was refused or is missing.
  auth,

  /// The provider's CLI is not installed.
  cliMissing,

  /// The provider's CLI did not answer in time.
  cliTimeout,

  unknown;

  /// Failures that usually pass by themselves: retried soon, and recent
  /// values stay on screen as current meanwhile.
  bool get transient =>
      this == rateLimited ||
      this == network ||
      this == timeout ||
      this == serverError;
}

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

/// The currencies DeepSeek documents for a balance.
enum BalanceCurrency {
  cny('CNY'),
  usd('USD');

  const BalanceCurrency(this.code);
  final String code;

  /// The currency for [code] ("CNY", "USD"), or null for anything else.
  static BalanceCurrency? fromCode(Object? code) {
    for (final c in values) {
      if (c.code == code) return c;
    }
    return null;
  }
}

final _balanceAmount = RegExp(r'^-?\d{1,12}(\.\d{1,4})?$');

/// A decimal string as a balance shows it: up to 12 integer and 4 fraction
/// digits, optionally negative ("110.00", "-1.5").
bool isBalanceAmount(Object? v) => v is String && _balanceAmount.hasMatch(v);

/// [amount] (a balance amount, see [isBalanceAmount]) rounded half away
/// from zero to [places] decimals, digit by digit (no doubles); "-0.00"
/// becomes "0.00". Every rounded form the app shows comes from here, so
/// the DeepSeek collector can check those forms too.
String roundDecimal(String amount, int places) {
  final negative = amount.startsWith('-');
  final parts = (negative ? amount.substring(1) : amount).split('.');
  final frac = parts.length > 1 ? parts[1] : '';
  final digits = parts[0] + frac.padRight(places + 1, '0').substring(0, places);
  var n = BigInt.parse(digits);
  final next = frac.length > places ? frac.codeUnitAt(places) - 0x30 : 0;
  if (next >= 5) n += BigInt.one;
  var text = n.toString().padLeft(places + 1, '0');
  if (places > 0) {
    final cut = text.length - places;
    text = '${text.substring(0, cut)}.${text.substring(cut)}';
  }
  return negative && n != BigInt.zero ? '-$text' : text;
}

/// "¥110.00", "\$5.00", "-¥1.50".
String balanceAmount(BalanceCurrency currency, String amount) {
  final symbol = switch (currency) {
    BalanceCurrency.cny => '¥',
    BalanceCurrency.usd => r'$',
  };
  return amount.startsWith('-')
      ? '-$symbol${amount.substring(1)}'
      : '$symbol$amount';
}

/// A balance for the widget's small tile: whole units from 100 up
/// ("¥110"), else two decimals ("¥9.50"); rounded by [roundDecimal].
String compactBalance(Balance b) {
  final cents = roundDecimal(b.total, 2);
  final whole = cents.replaceFirst('-', '').split('.').first;
  final text = whole.length >= 3 ? roundDecimal(b.total, 0) : cents;
  return balanceAmount(b.currency, text);
}

/// "충전 100.00 · 무료 10.00".
String balanceParts(Balance b) => '충전 ${b.toppedUp} · 무료 ${b.granted}';

/// Every text the app shows for [b] (card, widget tile, tray, Mori lines):
/// the DeepSeek collector checks these against the key, so the app must
/// show balances only through these functions.
List<String> balanceDisplayTexts(Balance b) => [
  balanceAmount(b.currency, b.total),
  compactBalance(b),
  balanceParts(b),
];

/// One prepaid balance of a provider that bills from a balance (DeepSeek),
/// in the provider's own decimal strings ("110.00"). Never a percent.
class Balance {
  final BalanceCurrency currency;
  final String total;

  /// Granted (not expired) part of [total].
  final String granted;

  /// Topped-up part of [total].
  final String toppedUp;

  const Balance({
    required this.currency,
    required this.total,
    required this.granted,
    required this.toppedUp,
  });

  Map<String, dynamic> toJson() => {
    'currency': currency.code,
    'total': total,
    'granted': granted,
    'toppedUp': toppedUp,
  };

  /// Throws [FormatException] for an unknown currency or an amount that
  /// is not [isBalanceAmount].
  factory Balance.fromJson(Map<String, dynamic> json) {
    final c = BalanceCurrency.fromCode(json['currency']);
    final t = json['total'];
    final g = json['granted'];
    final u = json['toppedUp'];
    if (c == null ||
        !isBalanceAmount(t) ||
        !isBalanceAmount(g) ||
        !isBalanceAmount(u)) {
      throw const FormatException('Invalid Balance JSON');
    }
    return Balance(
      currency: c,
      total: t as String,
      granted: g as String,
      toppedUp: u as String,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Balance &&
      other.currency == currency &&
      other.total == total &&
      other.granted == granted &&
      other.toppedUp == toppedUp;

  @override
  int get hashCode => Object.hash(currency, total, granted, toppedUp);

  @override
  String toString() => 'Balance(${currency.code} $total)';
}

/// The latest known state of one provider.
class ProviderSnapshot {
  final ProviderId provider;

  /// Plan id from the provider ("pro", "max_5x", "plus"); see
  /// `planDisplayName`.
  final String? plan;
  final List<UsageWindow> windows;

  /// UTC, time of the last successful fetch.
  final DateTime fetchedAt;
  final SnapshotStatus status;

  /// Korean hint for the user.
  final String? message;

  /// Balances of a balance-type provider (DeepSeek); empty for providers
  /// with usage windows.
  final List<Balance> balances;

  /// Whether the balance suffices for API calls; null when unknown or not
  /// a balance-type provider.
  final bool? balanceAvailable;

  /// Why the latest collection failed; null after a success.
  final FailureReason? failure;

  /// The provider's Retry-After with a [FailureReason.rateLimited]
  /// failure, when it gave a positive one.
  final Duration? retryAfter;

  /// UTC. Set by the poller on a [FailureReason.transient] failure that
  /// kept values: until then the values still show as current (see
  /// `inGrace`).
  final DateTime? graceUntil;

  /// The HTTP status of the failed request, when there was one (for the
  /// diagnostics; never a body or header).
  final int? httpStatus;

  /// Restored at start from the last run's saved values (see
  /// `readSnapshotCache`), not collected in this run.
  final bool cached;

  ProviderSnapshot({
    required this.provider,
    this.plan,
    required List<UsageWindow> windows,
    required DateTime fetchedAt,
    required this.status,
    this.message,
    List<Balance> balances = const [],
    this.balanceAvailable,
    this.failure,
    this.retryAfter,
    DateTime? graceUntil,
    this.cached = false,
    this.httpStatus,
  }) : windows = List.unmodifiable(windows),
       balances = List.unmodifiable(balances),
       fetchedAt = fetchedAt.toUtc(),
       graceUntil = graceUntil?.toUtc();

  /// Something to show: limits or a balance.
  bool get hasValues => windows.isNotEmpty || balances.isNotEmpty;

  /// Pass `null` explicitly to clear [plan], [message], [failure],
  /// [retryAfter] or [graceUntil].
  ProviderSnapshot copyWith({
    ProviderId? provider,
    Object? plan = _unset,
    List<UsageWindow>? windows,
    DateTime? fetchedAt,
    SnapshotStatus? status,
    Object? message = _unset,
    List<Balance>? balances,
    Object? balanceAvailable = _unset,
    Object? failure = _unset,
    Object? retryAfter = _unset,
    Object? graceUntil = _unset,
    bool? cached,
    Object? httpStatus = _unset,
  }) => ProviderSnapshot(
    provider: provider ?? this.provider,
    plan: identical(plan, _unset) ? this.plan : plan as String?,
    windows: windows ?? this.windows,
    fetchedAt: fetchedAt ?? this.fetchedAt,
    status: status ?? this.status,
    message: identical(message, _unset) ? this.message : message as String?,
    balances: balances ?? this.balances,
    balanceAvailable: identical(balanceAvailable, _unset)
        ? this.balanceAvailable
        : balanceAvailable as bool?,
    failure: identical(failure, _unset)
        ? this.failure
        : failure as FailureReason?,
    retryAfter: identical(retryAfter, _unset)
        ? this.retryAfter
        : retryAfter as Duration?,
    graceUntil: identical(graceUntil, _unset)
        ? this.graceUntil
        : graceUntil as DateTime?,
    cached: cached ?? this.cached,
    httpStatus: identical(httpStatus, _unset)
        ? this.httpStatus
        : httpStatus as int?,
  );

  Map<String, dynamic> toJson() => {
    'provider': provider.name,
    if (plan != null) 'plan': plan,
    'windows': [for (final w in windows) w.toJson()],
    'fetchedAt': fetchedAt.toIso8601String(),
    'status': status.name,
    if (message != null) 'message': message,
    if (balances.isNotEmpty) 'balances': [for (final b in balances) b.toJson()],
    if (balanceAvailable != null) 'balanceAvailable': balanceAvailable,
    if (failure != null) 'failure': failure!.name,
  };

  /// Throws [FormatException] when required keys are missing or mistyped.
  factory ProviderSnapshot.fromJson(Map<String, dynamic> json) {
    final provider = ProviderId.values.asNameMap()[json['provider']];
    final status = SnapshotStatus.values.asNameMap()[json['status']];
    final windows = json['windows'];
    final fetchedAt = json['fetchedAt'];
    final plan = json['plan'];
    final message = json['message'];
    final balances = json['balances'];
    final available = json['balanceAvailable'];
    final failure = FailureReason.values.asNameMap()[json['failure']];
    if (provider == null ||
        status == null ||
        windows is! List ||
        fetchedAt is! String) {
      throw const FormatException('Invalid ProviderSnapshot JSON');
    }
    return ProviderSnapshot(
      provider: provider,
      plan: plan is String ? plan : null,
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
      balances: [
        if (balances is List)
          for (final b in balances)
            if (b is Map<String, dynamic>)
              Balance.fromJson(b)
            else
              throw const FormatException('Invalid Balance JSON'),
      ],
      balanceAvailable: available is bool ? available : null,
      failure: failure,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProviderSnapshot &&
      other.provider == provider &&
      other.plan == plan &&
      _listEquals(other.windows, windows) &&
      other.fetchedAt == fetchedAt &&
      other.status == status &&
      other.message == message &&
      _listEquals(other.balances, balances) &&
      other.balanceAvailable == balanceAvailable &&
      other.failure == failure &&
      other.retryAfter == retryAfter &&
      other.graceUntil == graceUntil &&
      other.cached == cached &&
      other.httpStatus == httpStatus;

  @override
  int get hashCode => Object.hash(
    provider,
    plan,
    Object.hashAll(windows),
    fetchedAt,
    status,
    message,
    Object.hashAll(balances),
    balanceAvailable,
    failure,
    retryAfter,
    graceUntil,
    cached,
    httpStatus,
  );

  @override
  String toString() =>
      'ProviderSnapshot(${provider.name}, ${status.name}, plan: $plan, '
      'windows: $windows, balances: $balances, fetchedAt: $fetchedAt'
      '${failure == null ? '' : ', failure: ${failure!.name}'})';
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
