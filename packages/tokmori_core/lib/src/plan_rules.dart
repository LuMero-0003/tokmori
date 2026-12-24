/// Display names of the plan ids the collectors report. Claude ids come
/// from [claudePlanFromProfile] / [claudePlanFromCredentials]; Codex sends
/// ChatGPT's `planType` as is.
const _planNames = {
  'free': 'Free',
  'go': 'Go',
  'plus': 'Plus',
  'pro': 'Pro',
  'max': 'Max',
  'max_5x': 'Max 5x',
  'max_20x': 'Max 20x',
  'team': 'Team',
  'business': 'Business',
  'enterprise': 'Enterprise',
  'edu': 'Edu',
  'education': 'Edu',
  // Older snapshots (synced or cached) may carry Claude's raw types.
  'claude_free': 'Free',
  'claude_pro': 'Pro',
  'claude_max': 'Max',
  'claude_team': 'Team',
  'claude_enterprise': 'Enterprise',
};

/// "Free", "Pro", "Max 5x", "Plus" …; null for a missing or unknown plan
/// (the label is hidden rather than guessed).
String? planDisplayName(String? plan) => _planNames[canonicalPlan(plan)];

/// [plan] as this file spells it; null for a missing or unknown plan.
String? canonicalPlan(String? plan) {
  final id = plan?.trim().toLowerCase();
  return _planNames.containsKey(id) ? id : null;
}

/// Claude's current plan from `GET /api/oauth/profile`:
/// `organization.organization_type` ("claude_max", "claude_pro", …) and
/// `organization.rate_limit_tier` ("default_claude_max_5x", …), else the
/// account's `has_claude_max` / `has_claude_pro`. Null when unreadable.
String? claudePlanFromProfile(Map<String, dynamic> profile) {
  final org = profile['organization'];
  final account = profile['account'];
  if (org is Map) {
    final type = org['organization_type'];
    final tier = org['rate_limit_tier'];
    final plan = _claudePlan(
      type is String ? type : null,
      tier is String ? tier : null,
    );
    if (plan != null) return plan;
  }
  if (account is Map) {
    if (account['has_claude_max'] == true) return 'max';
    if (account['has_claude_pro'] == true) return 'pro';
  }
  return null;
}

/// Claude's plan as recorded in `.credentials.json` at sign-in
/// (`subscriptionType`, `rateLimitTier`). Can be out of date.
String? claudePlanFromCredentials(String? subscriptionType, String? tier) =>
    _claudePlan(subscriptionType, tier);

/// Only exact, known values count: an unknown type is hidden (null) even
/// when its tier looks like Max, and the multiplier comes only from the
/// known Max tiers.
String? _claudePlan(String? type, String? tier) {
  final t = type?.trim().toLowerCase().replaceFirst('claude_', '') ?? '';
  final r = tier?.trim().toLowerCase() ?? '';
  if (t == 'max') {
    return switch (r) {
      'default_claude_max_20x' => 'max_20x',
      'default_claude_max_5x' => 'max_5x',
      _ => 'max',
    };
  }
  return switch (t) {
    'pro' => 'pro',
    'free' => 'free',
    'team' => 'team',
    'enterprise' => 'enterprise',
    _ => null,
  };
}
