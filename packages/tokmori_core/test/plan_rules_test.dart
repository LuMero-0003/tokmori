import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  group('planDisplayName', () {
    test('known ids', () {
      expect(planDisplayName('free'), 'Free');
      expect(planDisplayName('pro'), 'Pro');
      expect(planDisplayName('plus'), 'Plus');
      expect(planDisplayName('max'), 'Max');
      expect(planDisplayName('max_5x'), 'Max 5x');
      expect(planDisplayName('max_20x'), 'Max 20x');
      expect(planDisplayName('team'), 'Team');
      expect(planDisplayName('business'), 'Business');
      expect(planDisplayName('enterprise'), 'Enterprise');
      expect(planDisplayName('go'), 'Go');
      expect(planDisplayName(' PLUS '), 'Plus');
      expect(planDisplayName('claude_max'), 'Max');
    });

    test('unknown or missing is hidden, not guessed', () {
      expect(planDisplayName(null), isNull);
      expect(planDisplayName(''), isNull);
      expect(planDisplayName('default_claude_ai'), isNull);
      expect(planDisplayName('something_new'), isNull);
    });
  });

  group('Claude plan', () {
    test('profile: organization type and tier', () {
      Map<String, dynamic> p(String? type, String? tier) => {
        'organization': {'organization_type': type, 'rate_limit_tier': tier},
      };
      expect(
        claudePlanFromProfile(p('claude_max', 'default_claude_max_5x')),
        'max_5x',
      );
      expect(
        claudePlanFromProfile(p('claude_max', 'default_claude_max_20x')),
        'max_20x',
      );
      expect(claudePlanFromProfile(p('claude_max', null)), 'max');
      expect(
        claudePlanFromProfile(p('claude_pro', 'default_claude_ai')),
        'pro',
      );
      expect(claudePlanFromProfile(p('claude_team', null)), 'team');
      expect(claudePlanFromProfile(p('claude_enterprise', null)), 'enterprise');
    });

    test('profile: only known values, never a guess', () {
      Map<String, dynamic> p(String? type, String? tier) => {
        'organization': {'organization_type': type, 'rate_limit_tier': tier},
      };
      // An unknown type is hidden even when the tier mentions Max.
      expect(
        claudePlanFromProfile(
          p('experimental', 'experimental_claude_max_preview_5x'),
        ),
        isNull,
      );
      expect(claudePlanFromProfile(p(null, 'default_claude_max_5x')), isNull);
      // A known type wins over a tier that disagrees with it.
      expect(
        claudePlanFromProfile(p('claude_pro', 'default_claude_max_20x')),
        'pro',
      );
      // Max with a tier that is not one of the known multipliers: just Max.
      expect(
        claudePlanFromProfile(p('claude_max', 'preview_claude_max_5x')),
        'max',
      );
      expect(claudePlanFromCredentials(null, 'default_claude_max_5x'), isNull);
    });

    test('profile: account flags when the organization says nothing', () {
      expect(
        claudePlanFromProfile({
          'account': {'has_claude_max': true, 'has_claude_pro': false},
        }),
        'max',
      );
      expect(
        claudePlanFromProfile({
          'account': {'has_claude_max': false, 'has_claude_pro': true},
        }),
        'pro',
      );
      expect(claudePlanFromProfile({'organization': 'x'}), isNull);
      expect(claudePlanFromProfile({}), isNull);
    });

    test('credentials', () {
      expect(claudePlanFromCredentials('pro', 'default_claude_ai'), 'pro');
      expect(
        claudePlanFromCredentials('max', 'default_claude_max_5x'),
        'max_5x',
      );
      expect(claudePlanFromCredentials('max', null), 'max');
      expect(claudePlanFromCredentials(null, null), isNull);
      expect(claudePlanFromCredentials('weird', null), isNull);
    });
  });
}
