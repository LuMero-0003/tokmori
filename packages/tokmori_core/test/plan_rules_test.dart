import 'dart:convert';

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

  group('plan change', () {
    test('text with a date', () {
      final c = PlanChange(plan: 'pro', effectiveAt: DateTime(2027, 3, 2, 9));
      expect(planChangeText(c), '3월 2일부터 Pro로 변경돼요');
      expect(
        planChangeText(
          PlanChange(plan: 'team', effectiveAt: DateTime(2027, 1, 5)),
        ),
        '1월 5일부터 Team으로 변경돼요',
      );
    });

    test('text without a date, unknown plan', () {
      expect(planChangeText(PlanChange(plan: 'free')), 'Free로 변경될 예정이에요');
      expect(planChangeText(PlanChange(plan: 'mystery')), isNull);
    });

    test('snapshot JSON: optional and additive', () {
      final s = ProviderSnapshot(
        provider: ProviderId.claude,
        plan: 'max_5x',
        planChange: PlanChange(
          plan: 'pro',
          effectiveAt: DateTime.utc(2027, 3, 2),
        ),
        windows: const [],
        fetchedAt: DateTime.utc(2026, 12, 19),
        status: SnapshotStatus.ok,
      );
      final back = ProviderSnapshot.fromJson(
        jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>,
      );
      expect(back, s);
      expect(back.planChange!.plan, 'pro');

      final old = ProviderSnapshot.fromJson({
        'provider': 'codex',
        'plan': 'plus',
        'windows': const [],
        'fetchedAt': '2026-12-19T00:00:00.000Z',
        'status': 'ok',
      });
      expect(old.planChange, isNull);
      expect(old.toJson().containsKey('planChange'), isFalse);
      expect(
        ProviderSnapshot.fromJson({...old.toJson(), 'planChange': 42})
            .planChange,
        isNull,
      );
    });
  });
}
