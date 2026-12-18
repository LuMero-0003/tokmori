import '../models.dart';

/// Token counts of one request or a sum of them. Every value is >= 0.
///
/// [input] is input that was neither read from nor written to a cache.
/// Claude reports it that way; for Codex, whose `input_tokens` includes
/// cached input, the reader subtracts the cached part.
class TokenCounts {
  final int input;
  final int cacheRead;

  /// Cache writes at the short-lived rate (Claude 5 minutes, OpenAI 30m).
  final int cacheWrite;

  /// Cache writes at the 1 hour rate (Claude only).
  final int cacheWrite1h;

  /// Includes reasoning output.
  final int output;

  const TokenCounts({
    this.input = 0,
    this.cacheRead = 0,
    this.cacheWrite = 0,
    this.cacheWrite1h = 0,
    this.output = 0,
  });

  static const zero = TokenCounts();

  int get total => input + cacheRead + cacheWrite + cacheWrite1h + output;

  /// Everything the model read for the request (what long-context price
  /// tiers are measured on).
  int get prompt => input + cacheRead + cacheWrite + cacheWrite1h;

  bool get isZero => total == 0;

  TokenCounts operator +(TokenCounts o) => TokenCounts(
    input: input + o.input,
    cacheRead: cacheRead + o.cacheRead,
    cacheWrite: cacheWrite + o.cacheWrite,
    cacheWrite1h: cacheWrite1h + o.cacheWrite1h,
    output: output + o.output,
  );

  List<int> toList() => [input, cacheRead, cacheWrite, cacheWrite1h, output];

  /// From [toList]; null when malformed.
  static TokenCounts? fromList(Object? v, [int start = 0]) {
    if (v is! List || v.length < start + 5) return null;
    final n = <int>[];
    for (var i = start; i < start + 5; i++) {
      final x = v[i];
      if (x is! int || x < 0) return null;
      n.add(x);
    }
    return TokenCounts(
      input: n[0],
      cacheRead: n[1],
      cacheWrite: n[2],
      cacheWrite1h: n[3],
      output: n[4],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TokenCounts &&
      other.input == input &&
      other.cacheRead == cacheRead &&
      other.cacheWrite == cacheWrite &&
      other.cacheWrite1h == cacheWrite1h &&
      other.output == output;

  @override
  int get hashCode =>
      Object.hash(input, cacheRead, cacheWrite, cacheWrite1h, output);

  @override
  String toString() => 'TokenCounts(${toList().join(', ')})';
}

/// One model request found in a local log: only these fields ever leave
/// the reader (no content, no account data).
class TokenRecord {
  /// UTC.
  final DateTime time;
  final ProviderId provider;

  /// Model id, already checked by `safeModel`.
  final String model;

  /// Working folder of the session. Used in memory to group by project;
  /// only its hash and folder names reach the store (see `ProjectInfo`).
  final String cwd;

  /// The project id when the folder itself is no longer known (a Codex
  /// session resumed from a saved scan).
  final String? project;
  final TokenCounts counts;

  /// Claude fast mode (`usage.speed == "fast"`).
  final bool fast;

  TokenRecord({
    required DateTime time,
    required this.provider,
    required this.model,
    required this.cwd,
    this.project,
    required this.counts,
    this.fast = false,
  }) : time = time.toUtc();
}

/// Price variant of a request, part of the aggregation key.
enum PriceVariant {
  standard(''),
  long('L'),
  fast('F'),
  fastLong('FL');

  const PriceVariant(this.code);
  final String code;

  static PriceVariant fromCode(String code) =>
      values.firstWhere((v) => v.code == code, orElse: () => standard);

  static PriceVariant of({required bool fast, required bool long}) => fast
      ? (long ? fastLong : PriceVariant.fast)
      : (long ? PriceVariant.long : standard);

  bool get isFast => this == fast || this == fastLong;
  bool get isLong => this == long || this == fastLong;
}
