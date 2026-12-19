import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  final t = defaultPriceTable;

  test('Claude cost uses separate 5m and 1h cache write rates', () {
    // Matches what Claude Code reported as costUSD for the same counts.
    final c = t.cost(
      ProviderId.claude,
      'claude-opus-5-5',
      PriceVariant.standard,
      const TokenCounts(
        input: 2,
        cacheRead: 49693,
        cacheWrite1h: 64866,
        output: 1794,
      ),
    );
    expect(c.usd, closeTo(0.5647546, 1e-6));
    expect(c.unpricedTokens, 0);
  });

  test('dated snapshot ids match their model, other suffixes do not', () {
    expect(t.find(ProviderId.claude, 'claude-sonnet-5-5-20261101'), isNotNull);
    expect(t.find(ProviderId.claude, 'claude-sonnet-5-5-mini'), isNull);
    expect(t.find(ProviderId.codex, 'claude-sonnet-5-5'), isNull);
    // Same length as a dated id, but not `-` and eight digits.
    expect(t.find(ProviderId.claude, 'claude-sonnet-5-5_20261101'), isNull);
    expect(t.find(ProviderId.claude, 'claude-sonnet-5-5-2026110a'), isNull);
    expect(t.find(ProviderId.claude, 'claude-sonnet-5-5-2026-110'), isNull);
    expect(t.find(ProviderId.claude, 'claude-sonnet-5-5-٢٠٢٦١١٠١'), isNull);
    expect(t.find(ProviderId.claude, 'claude-sonnet-5-5-202611011'), isNull);
    expect(t.find(ProviderId.claude, 'claude-sonnet-5-'), isNull);
    expect(t.find(ProviderId.claude, ''), isNull);
  });

  test('unknown model counts as unpriced tokens', () {
    final c = t.cost(
      ProviderId.codex,
      'codex-auto-review',
      PriceVariant.standard,
      const TokenCounts(input: 10, output: 5),
    );
    expect(c.usd, 0);
    expect(c.unpricedTokens, 15);
    expect(c.hasUnpriced, isTrue);
  });

  TokenRecord rec(
    ProviderId p,
    String model,
    TokenCounts c, {
    bool fast = false,
  }) => TokenRecord(
    time: DateTime.utc(2026, 12, 1),
    provider: p,
    model: model,
    cwd: '',
    counts: c,
    fast: fast,
  );

  test('long context tier follows each provider\'s threshold', () {
    // Haiku: prompt = input + cache read + cache writes > 100k.
    expect(
      t.variantOf(
        rec(
          ProviderId.claude,
          'claude-haiku-5-5',
          const TokenCounts(input: 10, cacheRead: 100000),
        ),
      ),
      PriceVariant.long,
    );
    expect(
      t.variantOf(
        rec(
          ProviderId.claude,
          'claude-haiku-5-5',
          const TokenCounts(input: 10, cacheRead: 99990),
        ),
      ),
      PriceVariant.standard,
    );
    // Opus has one price across its context window.
    expect(
      t.variantOf(
        rec(
          ProviderId.claude,
          'claude-opus-5-5',
          const TokenCounts(cacheRead: 900000),
        ),
      ),
      PriceVariant.standard,
    );
    // OpenAI: over 272,000 input tokens including cached.
    expect(
      t.variantOf(
        rec(
          ProviderId.codex,
          'gpt-6-sol',
          const TokenCounts(input: 1, cacheRead: 272000),
        ),
      ),
      PriceVariant.long,
    );
    final long = t.cost(
      ProviderId.codex,
      'gpt-6-sol',
      PriceVariant.long,
      const TokenCounts(input: 1000000, output: 1000000),
    );
    expect(long.usd, closeTo(4 + 15, 1e-9));
  });

  test('fast mode uses fast rates; a model without them is unpriced', () {
    expect(
      t.variantOf(
        rec(
          ProviderId.claude,
          'claude-opus-5-5',
          const TokenCounts(input: 1),
          fast: true,
        ),
      ),
      PriceVariant.fast,
    );
    final opus = t.cost(
      ProviderId.claude,
      'claude-opus-5-5',
      PriceVariant.fast,
      const TokenCounts(input: 1000000, output: 1000000),
    );
    expect(opus.usd, closeTo(8 + 40, 1e-9));
    final sonnet = t.cost(
      ProviderId.claude,
      'claude-sonnet-5-5',
      PriceVariant.fast,
      const TokenCounts(input: 7),
    );
    expect(sonnet.unpricedTokens, 7);
  });
}
