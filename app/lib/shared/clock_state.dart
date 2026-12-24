import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

/// State both the PC app and the phone app use; no Windows-only import may
/// be added here (the PC's own state is in `app_state.dart`).

/// Current time. Overridden in tests.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// False while the window is hidden (tray), minimized, or the app lifecycle
/// is hidden or paused; animations, timers and the clock pause. Losing focus
/// alone keeps it true. Collection and alerts go on regardless.
class AppVisible extends Notifier<bool> {
  bool _window = true;
  bool _lifecycle = true;

  @override
  bool build() => true;

  /// The window was shown (true) or hidden or minimized (false).
  void set(bool visible) {
    _window = visible;
    state = _window && _lifecycle;
  }

  void setLifecycle(AppLifecycleState s) {
    _lifecycle = s != AppLifecycleState.hidden && s != AppLifecycleState.paused;
    state = _window && _lifecycle;
  }
}

final appVisibleProvider = NotifierProvider<AppVisible, bool>(AppVisible.new);

/// "Now" for countdowns, "N분 전 갱신" and Mori's summary, shared by every
/// page. Ticks every 30 s while the window is visible, stops while hidden
/// and jumps to the current time as soon as the window is shown again.
final nowProvider = NotifierProvider<NowTicker, DateTime>(NowTicker.new);

class NowTicker extends Notifier<DateTime> {
  static const period = Duration(seconds: 30);

  @override
  DateTime build() {
    final clock = ref.watch(clockProvider);
    if (ref.watch(appVisibleProvider)) {
      final t = Timer.periodic(period, (_) => state = clock());
      ref.onDispose(t.cancel);
    }
    return clock();
  }
}
