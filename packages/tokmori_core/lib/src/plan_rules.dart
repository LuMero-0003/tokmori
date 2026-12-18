import 'models.dart';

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
String? planDisplayName(String? plan) {
  if (plan == null) return null;
  return _planNames[plan.trim().toLowerCase()];
}

/// "3월 2일부터 Pro로 변경돼요" (local date), "Pro로 변경될 예정이에요"
/// without a date; null when the target plan has no known name.
String? planChangeText(PlanChange change) {
  final name = planDisplayName(change.plan);
  if (name == null) return null;
  // Of the names above only "Team" (팀) ends in a consonant other than ㄹ.
  final particle = name == 'Team' ? '으로' : '로';
  final at = change.effectiveAt?.toLocal();
  if (at == null) return '$name$particle 변경될 예정이에요';
  return '${at.month}월 ${at.day}일부터 $name$particle 변경돼요';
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

String? _claudePlan(String? type, String? tier) {
  final t = type?.trim().toLowerCase().replaceFirst('claude_', '') ?? '';
  final r = tier?.trim().toLowerCase() ?? '';
  final isMax = t == 'max' || r.contains('claude_max');
  if (isMax) {
    if (r.endsWith('_20x')) return 'max_20x';
    if (r.endsWith('_5x')) return 'max_5x';
    return 'max';
  }
  return switch (t) {
    'pro' => 'pro',
    'free' => 'free',
    'team' => 'team',
    'enterprise' => 'enterprise',
    _ => null,
  };
}
