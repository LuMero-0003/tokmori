import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:window_manager/window_manager.dart';

import '../settings.dart';

const widgetSize = Size(320, 120);
const dashboardSize = Size(900, 560);
const dashboardMinSize = Size(640, 420);

/// Finds the app's top-level window. On Windows nativeapi only reports the
/// active window as "current", so this retries for a short while after the
/// first frame (the runner shows the window on the first frame).
Future<Window?> resolveAppWindow() async {
  for (var i = 0; i < 40; i++) {
    final w =
        na.Application.instance.getPrimaryWindow() ??
        WindowManager.instance.getCurrent();
    if (w != null) {
      na.Application.instance.setPrimaryWindow(w);
      return w;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return null;
}

/// Switches the single app window between dashboard and widget mode,
/// applies the widget pin and remembers bounds per mode.
class WindowController {
  WindowController(
    this._window, {
    required this.readSettings,
    required this.writeSettings,
    required this.onVisibilityChanged,
  }) {
    _listener = _window.addListener(_onEvent);
  }

  final Window _window;
  final Settings Function() readSettings;
  final Future<void> Function(Settings) writeSettings;
  final ValueChanged<bool> onVisibilityChanged;

  late final na.ListenerId _listener;
  WindowMode? _mode;
  bool _transitioning = false;
  bool _quitting = false;
  Timer? _saveBounds;

  WindowMode? get mode => _mode;
  bool get isVisible => _window.isVisible;

  /// Called when the dashboard's close button is pressed: the app goes to
  /// widget mode instead of exiting.
  VoidCallback? onCloseToWidget;

  Future<void> setMode(WindowMode m) async {
    if (_mode == m) {
      show();
      return;
    }
    _transitioning = true;
    try {
      final s = readSettings();
      final saved = _savedRect(s, m);
      if (m == WindowMode.widget) {
        _window.isAlwaysOnTop = false;
        _window.minimumSize = const Size(120, 60).toNative();
        _window.setFrameless(true);
        _window.isResizable = false;
        _window.isMaximizable = false;
        _window.isVisibleInTaskbar = false;
        _window.hasShadow = false;
        _window.backgroundColor = const Color(0x00000000).toNative();
        if (na.Window.isCornerPreferenceSupported()) {
          _window.setCornerPreference(na.WindowCornerPreference.round);
        }
        _window.bounds = (saved ?? _defaultWidgetRect()).toNative();
        _mode = m;
        await applyPin(s.widgetPin);
        _window.showInactive();
      } else {
        _window.isAlwaysOnBottom = false;
        _window.isAlwaysOnTop = false;
        _window.setFrameless(false);
        _window.titleBarStyle = na.TitleBarStyle.normal;
        _window.isResizable = true;
        _window.isMaximizable = true;
        _window.isVisibleInTaskbar = true;
        _window.hasShadow = true;
        _window.backgroundColor = const Color(0xFFFFF8EC).toNative();
        if (na.Window.isCornerPreferenceSupported()) {
          _window.setCornerPreference(na.WindowCornerPreference.default_);
        }
        _window.minimumSize = dashboardMinSize.toNative();
        _window.bounds = (saved ?? _centered(dashboardSize)).toNative();
        _window.title = '토큰모리';
        _mode = m;
        _window.show();
        _window.focus();
      }
      onVisibilityChanged(true);
    } finally {
      // Moves caused by the switch itself are not user placements.
      Timer(const Duration(milliseconds: 600), () => _transitioning = false);
    }
  }

  /// Desktop pin = always on bottom; only applies in widget mode.
  Future<void> applyPin(WidgetPin pin) async {
    if (_mode != WindowMode.widget) return;
    _window.isAlwaysOnTop = pin == WidgetPin.alwaysOnTop;
    _window.isAlwaysOnBottom = pin == WidgetPin.desktop;
  }

  void show() {
    if (_mode == WindowMode.widget) {
      _window.showInactive();
      final pin = readSettings().widgetPin;
      unawaited(applyPin(pin));
    } else {
      _window.show();
      _window.focus();
    }
    onVisibilityChanged(true);
  }

  void hide() {
    _window.hide();
    onVisibilityChanged(false);
  }

  void toggleVisible() => isVisible ? hide() : show();

  void startDragging() => _window.startDragging();

  /// Exits the app for real (tray "종료").
  void quit() {
    _quitting = true;
    _saveBounds?.cancel();
    _window.removeListener(_listener);
    if (!_window.close()) exit(0);
  }

  void _onEvent(WindowEvent e) {
    switch (e) {
      case WindowCloseRequestedEvent():
        if (_quitting) return;
        e.request.cancel();
        final cb = onCloseToWidget;
        if (cb != null) {
          cb();
        } else {
          unawaited(setMode(WindowMode.widget));
        }
      case WindowMovedEvent() || WindowResizedEvent():
        _scheduleBoundsSave();
      case WindowMinimizedEvent():
        onVisibilityChanged(false);
      case WindowRestoredEvent():
        onVisibilityChanged(true);
      default:
        break;
    }
  }

  void _scheduleBoundsSave() {
    if (_transitioning || _mode == null) return;
    _saveBounds?.cancel();
    _saveBounds = Timer(const Duration(milliseconds: 500), () {
      final m = _mode;
      if (_transitioning || m == null || _window.isMinimized) return;
      if (m == WindowMode.dashboard && _window.isMaximized) return;
      final r = _window.bounds.toRect();
      final s = readSettings();
      unawaited(
        writeSettings(
          s.copyWith(
            bounds: {
              ...s.bounds,
              m.name: [r.left, r.top, r.width, r.height],
            },
          ),
        ),
      );
    });
  }

  Rect? _savedRect(Settings s, WindowMode m) {
    final b = s.bounds[m.name];
    if (b == null) return null;
    final size = m == WindowMode.widget
        ? widgetSize
        : Size(
            b[2] < dashboardMinSize.width ? dashboardSize.width : b[2],
            b[3] < dashboardMinSize.height ? dashboardSize.height : b[3],
          );
    final r = Rect.fromLTWH(b[0], b[1], size.width, size.height);
    // Only restore a placement that is still mostly on a connected display.
    for (final d in na.DisplayManager.instance.getAll()) {
      final area = d.workArea.toRect();
      final overlap = area.intersect(r);
      if (!overlap.isEmpty &&
          overlap.width >= r.width / 2 &&
          overlap.height >= r.height / 2) {
        return r;
      }
    }
    return null;
  }

  Rect _primaryWorkArea() {
    final d = na.DisplayManager.instance.getPrimary();
    return d?.workArea.toRect() ?? const Rect.fromLTWH(0, 0, 1280, 720);
  }

  Rect _defaultWidgetRect() {
    final a = _primaryWorkArea();
    return Rect.fromLTWH(
      a.right - widgetSize.width - 24,
      a.bottom - widgetSize.height - 24,
      widgetSize.width,
      widgetSize.height,
    );
  }

  Rect _centered(Size size) {
    final a = _primaryWorkArea();
    return Rect.fromCenter(
      center: a.center,
      width: size.width,
      height: size.height,
    );
  }

  void dispose() {
    _saveBounds?.cancel();
    _window.removeListener(_listener);
  }
}
