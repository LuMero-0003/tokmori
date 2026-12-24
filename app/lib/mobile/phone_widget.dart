import 'package:tokmori_core/tokmori_core.dart';

import '../settings.dart' show WidgetPeriod;
import '../shared/provider_meta.dart';
import '../shared/usage_period.dart';
import '../shared/usage_ring.dart' show percentText;
import 'phone_copy.dart';
import 'phone_state.dart';

/// What the home-screen widget shows, for `UsageWidget.kt`. It is drawn
/// again later without Dart, so everything that depends on the time
/// ("3분 전", what is old, which reset is next) is left to `WidgetRules.kt`,
/// which `widget_rules.tsv` holds to the rules here and in the core.
///
/// Either `message` (a title and a detail instead of rings) or the values
/// of both periods, for each widget to show its own: [period] is the one of
/// a widget whose label was not tapped yet;
/// and the `generation` of the [link] they are of: the widget shows them
/// only while that is the link. Without a link the model says nothing else.
/// `WidgetContent.kt` checks all of it.
Map<String, Object> homeWidgetModel(
  PhoneLinkRecord? link,
  PhoneContent content, {
  required WidgetPeriod period,
  required bool showRemaining,
  required bool hideOnLockScreen,
}) => {
  if (link != null) ...{
    'generation': link.generation,
    ..._shown(
      content,
      period: period,
      showRemaining: showRemaining,
      hideOnLockScreen: hideOnLockScreen,
    ),
  },
};

Map<String, Object> _shown(
  PhoneContent content, {
  required WidgetPeriod period,
  required bool showRemaining,
  required bool hideOnLockScreen,
}) {
  Map<String, Object> message(String title, String detail) => {
    'message': {'title': title, 'detail': detail},
  };
  switch (content.problem) {
    case PhoneProblem.gone:
      return message('연결이 끊어졌어요', '눌러서 다시 연결해 주세요');
    case PhoneProblem.newer:
      return message(phoneProblemCopy(PhoneProblem.newer).title, '눌러서 확인해 주세요');
    default:
  }
  final payload = content.payload;
  if (payload == null) return message('아직 받은 값이 없어요', '눌러서 새로고침해 주세요');
  if (payload.providers.isEmpty) {
    return message('보여 줄 서비스가 없어요', 'PC의 토큰모리 설정에서 서비스를 켜 주세요');
  }
  return {
    'uploadedAt': payload.uploadedAt.millisecondsSinceEpoch,
    'first': period.name,
    'hideOnLockScreen': hideOnLockScreen,
    'periods': {
      for (final p in WidgetPeriod.values)
        p.name: _view(payload, p, showRemaining: showRemaining),
    },
  };
}

Map<String, Object> _view(
  SyncPayload payload,
  WidgetPeriod period, {
  required bool showRemaining,
}) {
  final rings = <Map<String, Object>>[];
  final resets = <Map<String, Object>>[];
  // What Mori's mood goes by: all limits of the period with current values.
  final mood = <Map<String, Object>>[];
  for (final MapEntry(key: id, value: entry) in payload.providers.entries) {
    final snap = periodView(
      phoneSnapshot(id, entry, uploadedAt: payload.uploadedAt),
      period,
    );
    final w = selectRings(snap.windows).outer;
    final used = w?.usedPercent;
    rings.add({
      // "Codex" and "Gemini" are known by their short names.
      'name': id == ProviderId.claude ? providerFullName(id) : providerName(id),
      if (used != null) ...{
        'text': percentText(used, showRemaining: showRemaining),
        'used': used,
        'share': showRemaining ? 100 - used : used,
        'level': levelFor(used, stale: snap.status != SnapshotStatus.ok).name,
        'resetAt': ?w!.resetAt?.millisecondsSinceEpoch,
      },
    });
    for (final w in snap.windows) {
      if (snap.status == SnapshotStatus.ok) {
        mood.add({
          'used': w.usedPercent,
          'resetAt': ?w.resetAt?.millisecondsSinceEpoch,
        });
      }
      if (w.resetAt case final at?) {
        resets.add({
          'name': providerName(id),
          'at': at.millisecondsSinceEpoch,
          'used': w.usedPercent,
        });
      }
    }
  }
  return {
    'period': periodLabel(period),
    'rings': rings,
    'resets': resets,
    'mood': mood,
  };
}
