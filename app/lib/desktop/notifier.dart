import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../shared/provider_meta.dart';
import '../shared/usage_ring.dart';

const alertsKey = 'alerts.v1';

/// "Codex 5시간 한도 80% 도달" / "Claude 주간 한도가 리셋됐어요".
String alertTitle(AlertEvent e) {
  final name = providerName(e.provider);
  return switch (e.kind) {
    AlertKind.threshold => '$name ${e.window.label} 한도 ${e.threshold}% 도달',
    AlertKind.reset => '$name ${e.window.label} 한도가 리셋됐어요',
  };
}

/// "35분 뒤 리셋돼요" for thresholds, current use for resets.
String alertBody(AlertEvent e, DateTime now) {
  final using = '지금 ${percentText(e.window.usedPercent)} 사용 중이에요';
  if (e.kind == AlertKind.reset) return using;
  final left = formatCountdown(e.window.resetAt, now);
  if (left.isEmpty) return using;
  if (left == '곧 갱신') return '곧 리셋돼요';
  return '$left 뒤 리셋돼요';
}

typedef NotificationSink = Future<void> Function(String title, String body);

/// Evaluates alert rules on every snapshot update, persists [AlertState]
/// under [alertsKey] and sends notifications when allowed.
class AlertService {
  AlertService({
    required this.prefs,
    required this.send,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _state = _load(prefs);

  final SharedPreferences prefs;
  final NotificationSink send;
  final DateTime Function() _clock;
  AlertState _state;

  static AlertState _load(SharedPreferences prefs) {
    final raw = prefs.getString(alertsKey);
    if (raw == null) return AlertState();
    try {
      final json = jsonDecode(raw);
      return json is Map<String, dynamic>
          ? AlertState.fromJson(json)
          : AlertState();
    } on FormatException {
      return AlertState();
    }
  }

  /// State always advances (so turning notifications back on does not replay
  /// old crossings); [notify] decides whether anything is shown.
  List<AlertEvent> onSnapshots(
    Map<ProviderId, ProviderSnapshot> snaps, {
    required List<int> thresholds,
    required bool notify,
  }) {
    final evaluator = AlertEvaluator(thresholds: thresholds, state: _state);
    final now = _clock().toUtc();
    final events = evaluator.evaluate(snaps, now);
    _state = evaluator.state;
    prefs.setString(alertsKey, jsonEncode(_state.toJson()));
    if (notify) {
      for (final e in events) {
        send(alertTitle(e), alertBody(e, now));
      }
    }
    return events;
  }
}
