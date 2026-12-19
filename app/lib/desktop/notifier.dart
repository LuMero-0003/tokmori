import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart' show clockProvider;
import '../settings.dart';
import '../shared/provider_meta.dart';
import '../shared/usage_ring.dart';

const alertsKey = 'alerts.v1';

/// When "알림 1시간 끄기" ends (UTC, ISO 8601); absent when not muted.
const alertMuteKey = 'alerts.muteUntil';
const alertMuteSpan = Duration(hours: 1);

/// The menu item: what it does now, or how long the pause still lasts.
String alertMuteLabel(DateTime? until, DateTime now) {
  if (until == null || !until.isAfter(now)) return '알림 1시간 끄기';
  final minutes = (until.difference(now).inSeconds / 60).ceil();
  return '알림 끔 · $minutes분 남음';
}

/// "알림 1시간 끄기": the end of the pause, or null. The end is an absolute
/// time, so a restart keeps it; it turns itself off when it is reached.
/// Alerts crossed meanwhile are recorded but not sent (see
/// [AlertService.onSnapshots]), so nothing piles up for the end.
class AlertMute extends Notifier<DateTime?> {
  Timer? _end;

  SharedPreferences get _prefs => ref.read(sharedPrefsProvider);

  @override
  DateTime? build() {
    ref.onDispose(() => _end?.cancel());
    final raw = readStringPref(_prefs, alertMuteKey);
    final until = raw == null ? null : DateTime.tryParse(raw);
    if (until == null || !until.isAfter(ref.read(clockProvider)())) {
      if (raw != null) unawaited(_prefs.remove(alertMuteKey));
      return null;
    }
    _schedule(until);
    return until;
  }

  bool get muted => state != null;

  /// Off for an hour, or back on when already off.
  void toggle() {
    _end?.cancel();
    if (state != null) {
      state = null;
      unawaited(_prefs.remove(alertMuteKey));
      return;
    }
    final until = ref.read(clockProvider)().add(alertMuteSpan);
    state = until;
    unawaited(_prefs.setString(alertMuteKey, until.toUtc().toIso8601String()));
    _schedule(until);
  }

  void _schedule(DateTime until) {
    _end?.cancel();
    final left = until.difference(ref.read(clockProvider)());
    _end = Timer(left.isNegative ? Duration.zero : left, () {
      if (!ref.mounted) return;
      state = null;
      unawaited(_prefs.remove(alertMuteKey));
    });
  }
}

final alertMuteProvider = NotifierProvider<AlertMute, DateTime?>(AlertMute.new);

/// "Codex 5시간 한도 80% 도달" / "Claude 주간 한도가 리셋됐어요".
String alertTitle(AlertEvent e) {
  final name = providerName(e.provider);
  return switch (e.kind) {
    AlertKind.threshold => '$name ${e.window.label} 한도 ${e.threshold}% 도달',
    AlertKind.reset => '$name ${e.window.label} 한도가 리셋됐어요',
  };
}

/// "35분 뒤 리셋돼요" for thresholds, current use for resets. A reset time
/// already past (the provider still reports the old use) says so.
String alertBody(AlertEvent e, DateTime now) {
  final using = '지금 ${percentText(e.window.usedPercent)} 사용 중이에요';
  if (e.kind == AlertKind.reset) return using;
  final left = formatCountdown(e.window.resetAt, now);
  if (left.isEmpty) return using;
  if (left == resetPassedText) return '리셋 시각이 지나 갱신을 기다리고 있어요';
  if (left == resetSoonText) return '곧 리셋돼요';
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
  Future<void> _saving = Future.value();
  bool _unsaved = false;

  static AlertState _load(SharedPreferences prefs) {
    final raw = readStringPref(prefs, alertsKey);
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
    _unsaved = true;
    _saving = _saving.then((_) => _persist());
    if (notify) {
      for (final e in events) {
        send(alertTitle(e), alertBody(e, now));
      }
    }
    return events;
  }

  /// Waits until the latest state is on disk (retrying a failed write once).
  Future<void> flush() {
    if (!_unsaved) return _saving;
    return _saving = _saving.then((_) => _persist());
  }

  Future<void> _persist() async {
    if (!_unsaved) return;
    _unsaved = false;
    final ok = await prefs.setString(alertsKey, jsonEncode(_state.toJson()));
    if (!ok) {
      // Kept for the next evaluation or flush.
      _unsaved = true;
      stderr.writeln('alerts: state could not be saved');
    }
  }
}
