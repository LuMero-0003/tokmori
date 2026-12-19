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
String alertMuteLabel(Duration? left) {
  if (left == null || left <= Duration.zero) return '알림 1시간 끄기';
  final minutes = (left.inSeconds / 60).ceil();
  return '알림 끔 · $minutes분 남음';
}

/// Whether alerts are sent now: on in the settings and not paused.
bool alertsAllowed({required bool enabled, required AlertMute mute}) =>
    enabled && !mute.active;

/// Time that only moves forward (not with the wall clock).
final monotonicProvider = Provider<Duration Function()>((ref) {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
});

/// "알림 1시간 끄기": the wall-clock end of the pause (for display), or
/// null.
///
/// While running, the pause lasts [alertMuteSpan] of monotonic time, so
/// changing the system clock neither ends nor extends it. The absolute end
/// is saved only for a restart (at most [alertMuteSpan] from then), and is
/// rewritten when the wall clock moved ([sync]). Alerts crossed meanwhile
/// are recorded but not sent (see [AlertService.onSnapshots]), so nothing
/// piles up for the end.
class AlertMute extends Notifier<DateTime?> {
  Timer? _end;
  Duration? _endMono;

  SharedPreferences get _prefs => ref.read(sharedPrefsProvider);
  DateTime _now() => ref.read(clockProvider)();
  Duration _mono() => ref.read(monotonicProvider)();

  @override
  DateTime? build() {
    ref.onDispose(() => _end?.cancel());
    _endMono = null;
    final raw = readStringPref(_prefs, alertMuteKey);
    final until = raw == null ? null : DateTime.tryParse(raw);
    var left = until?.difference(_now());
    if (left == null || left <= Duration.zero) {
      if (raw != null) unawaited(_prefs.remove(alertMuteKey));
      return null;
    }
    // Saved before the clock went back: never more than a whole pause.
    final clamped = left > alertMuteSpan;
    return _start(clamped ? alertMuteSpan : left, save: clamped);
  }

  /// Pause time left; null when not paused.
  Duration? get left {
    final end = _endMono;
    if (end == null) return null;
    final l = end - _mono();
    return l > Duration.zero ? l : Duration.zero;
  }

  /// Paused right now (ends a pause whose time is up).
  bool get active {
    sync();
    return _endMono != null;
  }

  /// [on]: paused for an hour unless already paused; otherwise back on.
  void set({required bool on}) {
    if (on == active) return;
    if (on) {
      state = _start(alertMuteSpan, save: true);
    } else {
      _stop();
    }
  }

  /// Off for an hour, or back on when paused.
  void toggle() {
    if (active) {
      _stop();
    } else {
      state = _start(alertMuteSpan, save: true);
    }
  }

  /// Ends a finished pause; after a wall-clock change, moves the displayed
  /// and saved end to now + time left.
  void sync() {
    final l = left;
    if (l == null) return;
    if (l <= Duration.zero) {
      _stop();
      return;
    }
    final end = _now().add(l);
    final shown = state;
    if (shown == null ||
        end.difference(shown).abs() > const Duration(minutes: 1)) {
      state = end;
      _save(end);
    }
  }

  DateTime _start(Duration left, {required bool save}) {
    _endMono = _mono() + left;
    final end = _now().add(left);
    if (save) _save(end);
    _end?.cancel();
    _end = Timer(left, _onTimer);
    return end;
  }

  void _onTimer() {
    if (!ref.mounted) return;
    sync();
    // Timers may fire a little early: wait out the rest.
    final l = left;
    if (l != null && l > Duration.zero) _end = Timer(l, _onTimer);
  }

  void _stop() {
    _end?.cancel();
    _endMono = null;
    state = null;
    unawaited(_prefs.remove(alertMuteKey));
  }

  void _save(DateTime end) =>
      unawaited(_prefs.setString(alertMuteKey, end.toUtc().toIso8601String()));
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
