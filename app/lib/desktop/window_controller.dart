import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:window_manager/window_manager.dart';

import '../settings.dart';

const widgetSize = Size(320, 120);
const dashboardSize = Size(900, 560);
const dashboardMinSize = Size(640, 420);

/// Finds the app's top-level window. With [hwnd] (from the runner) only the
/// window with that handle is accepted, so another window of the process
/// (a tray menu, a dialog) is never picked up by mistake. Retries for a
/// while because the runner shows the window on the first frame.
Future<Window?> resolveAppWindow({
  int? hwnd,
  Duration timeout = const Duration(seconds: 4),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    final w = _findAppWindow(hwnd);
    if (w != null) {
      na.Application.instance.setPrimaryWindow(w);
      return w;
    }
    if (DateTime.now().isAfter(deadline)) return null;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Window? _findAppWindow(int? hwnd) {
  final candidates = <Window?>[
    na.Application.instance.getPrimaryWindow(),
    WindowManager.instance.getCurrent(),
    if (hwnd != null) ...WindowManager.instance.getAll(),
  ];
  for (final w in candidates) {
    if (w == null) continue;
    if (hwnd == null || w.nativeObject.address == hwnd) return w;
  }
  return null;
}

/// Where a saved window rect may be restored: moved (and if needed shrunk)
/// into the work area it overlaps most, so the whole window, title bar
/// included, is reachable. Null when it overlaps no work area at all.
Rect? fitToWorkAreas(Rect r, Iterable<Rect> workAreas) {
  Rect? best;
  var bestOverlap = 0.0;
  for (final a in workAreas) {
    final o = a.intersect(r);
    if (o.width <= 0 || o.height <= 0) continue;
    final overlap = o.width * o.height;
    if (overlap > bestOverlap) {
      bestOverlap = overlap;
      best = a;
    }
  }
  final area = best;
  if (area == null) return null;
  final w = r.width > area.width ? area.width : r.width;
  final h = r.height > area.height ? area.height : r.height;
  final left = r.left.clamp(area.left, area.right - w).toDouble();
  final top = r.top.clamp(area.top, area.bottom - h).toDouble();
  return Rect.fromLTWH(left, top, w, h);
}

/// The order in which the two pin flags are written. On Windows, clearing
/// "always on bottom" also clears "topmost", so the flag being turned on
/// must come last.
List<(String, bool)> pinSteps(WidgetPin pin) => pin == WidgetPin.alwaysOnTop
    ? const [('bottom', false), ('top', true)]
    : const [('top', false), ('bottom', true)];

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

  /// Bumped on every mode switch; a timer from an older switch or an older
  /// mode never touches the current one.
  int _generation = 0;
  bool _transitioning = false;
  bool _disposed = false;
  Timer? _transitionEnd;
  Timer? _saveBounds;
  WindowMode? _pendingSaveMode;

  WindowMode? get mode => _mode;
  bool get isVisible => _window.isVisible;

  /// Called when the dashboard's close button is pressed: the app goes to
  /// widget mode instead of exiting.
  VoidCallback? onCloseToWidget;

  /// Puts the (hidden) window into mode [m]: frame, flags and bounds, but
  /// does not show it. The app shows it with [show] once the first frame of
  /// [m] is drawn at the new size, so neither a dashboard squeezed into the
  /// widget's bounds nor a widget with a title bar is ever on screen.
  Future<void> place(WindowMode m) async {
    if (_mode == m) return;
    // Keep a placement the user just made in the mode being left.
    await flushBounds();
    final gen = ++_generation;
    _transitioning = true;
    _transitionEnd?.cancel();
    try {
      // Hidden for the switch only: not a tray hide, so the app stays
      // "visible" (no paused UI, no auto-install).
      if (_window.isVisible) _window.hide();
      final s = readSettings();
      final saved = _savedRect(s, m);
      if (m == WindowMode.widget) {
        _window.minimumSize = const Size(120, 60).toNative();
        _window.setFrameless(true);
        _window.isResizable = false;
        _window.isMaximizable = false;
        _window.isVisibleInTaskbar = false;
        _window.hasShadow = false;
        _window.backgroundColor = const Color(0x00000000).toNative();
        if (na.Window.isCornerPreferenceSupported()) {
          // Not `round`: DWM would draw its rounded frame, border and shadow
          // around the whole (transparent) window, showing as a grey
          // rectangle around the card. The card draws its own corners.
          _window.setCornerPreference(na.WindowCornerPreference.doNotRound);
        }
        _window.bounds = (saved ?? _defaultWidgetRect()).toNative();
        _mode = m;
        await applyPin(s.widgetPin);
      } else {
        _window.isAlwaysOnBottom = false;
        _window.isAlwaysOnTop = false;
        _window.setFrameless(false);
        _window.titleBarStyle = na.TitleBarStyle.normal;
        _window.isResizable = true;
        _window.isMaximizable = true;
        _window.isVisibleInTaskbar = true;
        _window.hasShadow = true;
        _window.backgroundColor = _dashboardBackground.toNative();
        if (na.Window.isCornerPreferenceSupported()) {
          _window.setCornerPreference(na.WindowCornerPreference.default_);
        }
        _window.minimumSize = dashboardMinSize.toNative();
        _window.bounds = (saved ?? _centered(dashboardSize)).toNative();
        _window.title = '토큰모리';
        _mode = m;
      }
    } finally {
      // Moves caused by the switch itself are not user placements.
      _transitionEnd = Timer(const Duration(milliseconds: 600), () {
        if (gen == _generation) _transitioning = false;
      });
    }
  }

  /// Background behind the dashboard before Flutter paints (light or dark).
  Color _dashboardBackground = const Color(0xFFFFF8EC);
  set dashboardBackground(Color c) {
    _dashboardBackground = c;
    if (_mode == WindowMode.dashboard) _window.backgroundColor = c.toNative();
  }

  /// Logical size of the client area Flutter draws into.
  Size get contentSize => _window.contentSize.toSize();

  /// Desktop pin = always on bottom; only applies in widget mode.
  Future<void> applyPin(WidgetPin pin) async {
    if (_mode != WindowMode.widget) return;
    for (final (flag, on) in pinSteps(pin)) {
      if (flag == 'top') {
        _window.isAlwaysOnTop = on;
      } else {
        _window.isAlwaysOnBottom = on;
      }
    }
  }

  void show() {
    if (_mode == WindowMode.widget) {
      _window.showInactive();
      final pin = readSettings().widgetPin;
      unawaited(applyPin(pin));
    } else {
      if (_window.isMinimized) _window.restore();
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

  void _onEvent(WindowEvent e) {
    switch (e) {
      case WindowCloseRequestedEvent():
        e.request.cancel();
        final cb = onCloseToWidget;
        if (cb != null) {
          cb();
        } else {
          unawaited(place(WindowMode.widget).then((_) => show()));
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
    final m = _mode;
    if (_transitioning || m == null || _disposed) return;
    _saveBounds?.cancel();
    _pendingSaveMode = m;
    final gen = _generation;
    _saveBounds = Timer(const Duration(milliseconds: 500), () {
      if (gen != _generation || _mode != m) return;
      unawaited(flushBounds());
    });
  }

  /// Writes a pending placement now (before a mode switch and on quit).
  Future<void> flushBounds() async {
    final m = _pendingSaveMode;
    _saveBounds?.cancel();
    _saveBounds = null;
    _pendingSaveMode = null;
    if (m == null || m != _mode || _window.isMinimized) return;
    if (m == WindowMode.dashboard && _window.isMaximized) return;
    final r = _window.bounds.toRect();
    final s = readSettings();
    await writeSettings(
      s.copyWith(
        bounds: {
          ...s.bounds,
          m.name: [r.left, r.top, r.width, r.height],
        },
      ),
    );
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
    return fitToWorkAreas(Rect.fromLTWH(b[0], b[1], size.width, size.height), [
      for (final d in na.DisplayManager.instance.getAll()) d.workArea.toRect(),
    ]);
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
    if (_disposed) return;
    _disposed = true;
    _saveBounds?.cancel();
    _transitionEnd?.cancel();
    _window.removeListener(_listener);
  }
}

/// Logs that window modes are unavailable (no native window).
void logNoWindow() =>
    stderr.writeln('window: app window not found; staying in dashboard mode');
