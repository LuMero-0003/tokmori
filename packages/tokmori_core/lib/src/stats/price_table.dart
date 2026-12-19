import '../models.dart';
import 'token_counts.dart';

/// USD per million tokens.
class Rates {
  final double input;
  final double cacheRead;
  final double cacheWrite;

  /// 1 hour cache writes (Claude); null where the provider has none.
  final double? cacheWrite1h;
  final double output;

  const Rates({
    required this.input,
    required this.cacheRead,
    required this.cacheWrite,
    this.cacheWrite1h,
    required this.output,
  });

  double cost(TokenCounts c) =>
      (c.input * input +
          c.cacheRead * cacheRead +
          c.cacheWrite * cacheWrite +
          c.cacheWrite1h * (cacheWrite1h ?? cacheWrite) +
          c.output * output) /
      1e6;
}

class ModelPrice {
  final ProviderId provider;

  /// Exact model id; a dated snapshot (`<model>-YYYYMMDD`) matches too.
  final String model;
  final Rates standard;

  /// Requests whose prompt ([TokenCounts.prompt]) is over [longOver]
  /// tokens pay [long] for all of their tokens.
  final int? longOver;
  final Rates? long;
  final Rates? fast;

  const ModelPrice({
    required this.provider,
    required this.model,
    required this.standard,
    this.longOver,
    this.long,
    this.fast,
  });

  /// Called for every log line read and every bucket priced, so it builds
  /// no strings or patterns.
  bool matches(ProviderId p, String id) {
    if (p != provider) return false;
    final n = model.length;
    if (id.length == n) return id == model;
    if (id.length != n + 9 || !id.startsWith(model)) return false;
    if (id.codeUnitAt(n) != 0x2D /* - */ ) return false;
    for (var i = n + 1; i < id.length; i++) {
      final c = id.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) return false;
    }
    return true;
  }

  /// Rates for [variant], or null when that variant has no known price.
  Rates? ratesFor(PriceVariant variant) => switch (variant) {
    PriceVariant.standard => standard,
    PriceVariant.long => long,
    PriceVariant.fast => fast,
    // Fast mode prices hold across the full context window (Anthropic).
    PriceVariant.fastLong => fast,
  };
}

/// The cost of some tokens: [usd] for the priced part, plus the tokens
/// left out because their model (or variant) has no known price.
class CostSum {
  final double usd;
  final int unpricedTokens;
  const CostSum(this.usd, this.unpricedTokens);
  static const zero = CostSum(0, 0);
  CostSum operator +(CostSum o) =>
      CostSum(usd + o.usd, unpricedTokens + o.unpricedTokens);
  bool get hasUnpriced => unpricedTokens > 0;
}

class PriceTable {
  /// Shown on the statistics page ("단가 기준일").
  final DateTime asOf;
  final List<ModelPrice> prices;

  /// Bump when a long-context threshold changes: requests were sorted into
  /// variants with the old one, so the token store is rebuilt.
  final int variantRulesVersion;

  const PriceTable({
    required this.asOf,
    required this.prices,
    required this.variantRulesVersion,
  });

  ModelPrice? find(ProviderId provider, String model) {
    for (final p in prices) {
      if (p.matches(provider, model)) return p;
    }
    return null;
  }

  /// The variant a request is aggregated under.
  PriceVariant variantOf(TokenRecord r) {
    final p = find(r.provider, r.model);
    final over = p?.longOver;
    final long = over != null && r.counts.prompt > over;
    return PriceVariant.of(fast: r.fast, long: long);
  }

  CostSum cost(
    ProviderId provider,
    String model,
    PriceVariant variant,
    TokenCounts counts,
  ) {
    final rates = find(provider, model)?.ratesFor(variant);
    if (rates == null) return CostSum(0, counts.total);
    return CostSum(rates.cost(counts), 0);
  }
}

/// Official list prices (USD per million tokens), checked 2026-12-19:
/// - Anthropic: https://platform.claude.com/docs/en/about-claude/pricing
/// - OpenAI: https://developers.openai.com/api/docs/pricing ("Standard
///   pricing data"; Long above 272,000 input tokens incl. cached input)
/// Only models seen in local logs are listed; anything else shows
/// "단가 없음". Not included: web search fees, US-only inference (1.1x),
/// OpenAI fast/priority tiers (logs do not say which tier a request used).
final defaultPriceTable = PriceTable(
  asOf: DateTime(2026, 12, 19),
  variantRulesVersion: 1,
  prices: const [
    ModelPrice(
      provider: ProviderId.claude,
      model: 'claude-opus-5-5',
      standard: Rates(
        input: 4,
        cacheWrite: 5,
        cacheWrite1h: 8,
        cacheRead: 0.20,
        output: 20,
      ),
      // Caching multipliers apply on top of fast mode prices.
      fast: Rates(
        input: 8,
        cacheWrite: 10,
        cacheWrite1h: 16,
        cacheRead: 0.40,
        output: 40,
      ),
    ),
    ModelPrice(
      provider: ProviderId.claude,
      model: 'claude-sonnet-5-5',
      standard: Rates(
        input: 2,
        cacheWrite: 2.50,
        cacheWrite1h: 4,
        cacheRead: 0.10,
        output: 10,
      ),
    ),
    ModelPrice(
      provider: ProviderId.claude,
      model: 'claude-haiku-5-5',
      standard: Rates(
        input: 0.10,
        cacheWrite: 0.125,
        cacheWrite1h: 0.20,
        cacheRead: 0.01,
        output: 0.50,
      ),
      longOver: 100000,
      long: Rates(
        input: 0.50,
        cacheWrite: 0.625,
        cacheWrite1h: 1,
        cacheRead: 0.05,
        output: 2.50,
      ),
    ),
    ModelPrice(
      provider: ProviderId.claude,
      model: 'claude-fable-5-2',
      standard: Rates(
        input: 8,
        cacheWrite: 10,
        cacheWrite1h: 16,
        cacheRead: 0.20,
        output: 40,
      ),
      fast: Rates(
        input: 16,
        cacheWrite: 20,
        cacheWrite1h: 32,
        cacheRead: 0.40,
        output: 80,
      ),
    ),
    ModelPrice(
      provider: ProviderId.codex,
      model: 'gpt-6.3-astra',
      standard: Rates(input: 8, cacheRead: 0.40, cacheWrite: 10, output: 40),
      longOver: 272000,
      long: Rates(input: 16, cacheRead: 0.80, cacheWrite: 20, output: 60),
    ),
    ModelPrice(
      provider: ProviderId.codex,
      model: 'gpt-6.2-astra',
      standard: Rates(input: 8, cacheRead: 0.40, cacheWrite: 10, output: 40),
      longOver: 272000,
      long: Rates(input: 16, cacheRead: 0.80, cacheWrite: 20, output: 60),
    ),
    ModelPrice(
      provider: ProviderId.codex,
      model: 'gpt-6-astra',
      standard: Rates(input: 10, cacheRead: 1, cacheWrite: 12.50, output: 50),
      longOver: 272000,
      long: Rates(input: 20, cacheRead: 2, cacheWrite: 25, output: 75),
    ),
    ModelPrice(
      provider: ProviderId.codex,
      model: 'gpt-6.2-sol',
      standard: Rates(input: 2, cacheRead: 0.10, cacheWrite: 2.50, output: 10),
      longOver: 272000,
      long: Rates(input: 4, cacheRead: 0.20, cacheWrite: 5, output: 15),
    ),
    ModelPrice(
      provider: ProviderId.codex,
      model: 'gpt-6.1-sol',
      standard: Rates(input: 2, cacheRead: 0.10, cacheWrite: 2.50, output: 10),
      longOver: 272000,
      long: Rates(input: 4, cacheRead: 0.20, cacheWrite: 5, output: 15),
    ),
    ModelPrice(
      provider: ProviderId.codex,
      model: 'gpt-6-sol',
      standard: Rates(input: 2, cacheRead: 0.20, cacheWrite: 2.50, output: 10),
      longOver: 272000,
      long: Rates(input: 4, cacheRead: 0.40, cacheWrite: 5, output: 15),
    ),
    ModelPrice(
      provider: ProviderId.codex,
      model: 'gpt-5.6-sol',
      standard: Rates(input: 5, cacheRead: 0.50, cacheWrite: 6.25, output: 30),
      longOver: 272000,
      long: Rates(input: 10, cacheRead: 1, cacheWrite: 12.50, output: 45),
    ),
  ],
);
