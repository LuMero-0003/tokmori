import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:window_manager/window_manager.dart';

import '../settings.dart';
import 'native_shell.dart';
import 'window_geometry.dart';

export 'window_geometry.dart';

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

/// Where the visible rect [visible] (physical px) is, as a place to keep:
/// relative to the monitor it is on most, with that monitor's DPI.
SavedPlace placeOf(Rect visible, List<MonitorInfo> monitors) {
  final i = monitorIndexFor(visible, monitors);
  final mon = monitors[i];
  return SavedPlace(i, visible.shift(-mon.frame.topLeft), mon.dpi);
}

/// The most recently saved place of mode [mode] on any layout.
SavedPlace? recentPlace(
  Map<String, Map<String, List<double>>> layouts,
  String mode,
) {
  for (final l in layouts.values.toList().reversed) {
    final p = SavedPlace.fromList(l[mode]);
    if (p != null) return p;
  }
  return null;
}

/// A point of the logical screen space windows had before 0.3.6
/// (nativeapi's: the primary monitor at its physical origin, each monitor
/// its physical size over its scale), as the monitor it is on and the
/// physical point. Exact on the primary monitor; on others it stands as
/// near as that space allows.
(int, Offset) legacyPoint(Offset p, List<MonitorInfo> monitors) {
  final ps = monitors[primaryIndex(monitors)].scale;
  Rect logical(MonitorInfo m) => Rect.fromLTWH(
    m.frame.left / ps,
    m.frame.top / ps,
    m.frame.width / m.scale,
    m.frame.height / m.scale,
  );
  var best = -1;
  for (var i = 0; i < monitors.length; i++) {
    if (logical(monitors[i]).contains(p)) {
      best = i;
      break;
    }
  }
  if (best < 0) best = nearestIndex(p, [for (final m in monitors) logical(m)]);
  final m = monitors[best];
  return (best, m.frame.topLeft + (p - logical(m).topLeft) * m.scale);
}

/// Where the window in mode [m] goes on the monitors [monitors] (layout
/// [key]), as a visible rect in physical px:
/// - placed on this layout before: there, at that size;
/// - otherwise at the size last chosen on any layout (or before 0.3.6, or
///   the default), at [current] (where Windows put it) when given, else
///   where it was last put on another layout, scaled to this monitor;
/// - the widget's default: the primary monitor's bottom right corner; the
///   dashboard's: its centre.
/// Always fitted into the work area of the monitor it lands on
/// ([fitVisible]).
Rect targetVisible(
  WindowMode m,
  List<MonitorInfo> monitors,
  String key,
  Settings s, {
  Rect? current,
}) {
  final own = SavedPlace.fromList(s.layoutBounds[key]?[m.name]);
  if (own != null && own.monitor < monitors.length) {
    final mon = monitors[own.monitor];
    return fitVisible(
      own.rect.topLeft + mon.frame.topLeft,
      own.logicalSize,
      m,
      mon,
    );
  }
  final recent = recentPlace(s.layoutBounds, m.name);
  final old = recent == null ? s.bounds[m.name] : null;
  final legacy = old != null && old.length == 4 && old[2] > 0 && old[3] > 0
      ? old
      : null;
  final Size want;
  if (recent != null) {
    want = recent.logicalSize;
  } else if (legacy != null) {
    // A window rect then: the widget's card is inset in it.
    want = m == WindowMode.widget
        ? Size(legacy[2] * (1 - 2 * widgetInsetRatio), 0)
        : Size(legacy[2], legacy[3]);
  } else {
    want = m == WindowMode.widget ? Size.zero : dashboardSize;
  }
  if (current != null) {
    final mon = monitors[monitorIndexFor(current, monitors)];
    return fitVisible(current.topLeft, want, m, mon);
  }
  if (recent != null) {
    final i = recent.monitor < monitors.length
        ? recent.monitor
        : primaryIndex(monitors);
    final mon = monitors[i];
    final at = recent.rect.topLeft * (mon.dpi / recent.dpi);
    return fitVisible(mon.frame.topLeft + at, want, m, mon);
  }
  if (legacy != null) {
    final (i, at) = legacyPoint(Offset(legacy[0], legacy[1]), monitors);
    final mon = monitors[i];
    final inset = m == WindowMode.widget
        ? legacy[2] * widgetInsetRatio * mon.scale
        : 0.0;
    return fitVisible(at + Offset(inset, inset), want, m, mon);
  }
  final mon = monitors[primaryIndex(monitors)];
  final size = visibleLogicalSize(want, m) * mon.scale;
  final work = mon.work;
  final at = m == WindowMode.widget
      ? Offset(
          work.right - size.width - 28 * mon.scale,
          work.bottom - size.height - 28 * mon.scale,
        )
      : work.center - Offset(size.width / 2, size.height / 2);
  return fitVisible(at, want, m, mon);
}

/// [layouts] with [mode]'s place [b] saved for the layout [key], that
/// layout now the most recent (last); the oldest are dropped beyond
/// [maxRememberedLayouts].
Map<String, Map<String, List<double>>> rememberLayoutBounds(
  Map<String, Map<String, List<double>>> layouts,
  String key,
  String mode,
  List<double> b,
) {
  final next = {...layouts};
  final own = {...?next.remove(key), mode: b};
  next[key] = own;
  while (next.length > maxRememberedLayouts) {
    next.remove(next.keys.first);
  }
  return next;
}

/// The order in which the two pin flags are written. On Windows, clearing
/// "always on bottom" also clears "topmost", so the flag being turned on
/// must come last.
List<(String, bool)> pinSteps(WidgetPin pin) => pin == WidgetPin.alwaysOnTop
    ? const [('bottom', false), ('top', true)]
    : const [('top', false), ('bottom', true)];

/// Starts a one-shot timer (tests pass their own clock).
typedef Schedule = Timer Function(Duration after, void Function() run);

/// Switches the single app window between dashboard and widget mode,
/// applies the widget pin and remembers its place per display layout.
///
/// Who moved the window is the runner's to say, not a matter of time:
/// only a drag or resize by the user (a move-size loop, or a keyboard move
/// with the Windows key: "userPlaced") and the user's own commands (a
/// size reset) are saved. Windows moving it after a display change, and
/// every placement of the controller's own, never are.
class WindowController {
  WindowController(
    this._window, {
    required this.shell,
    required this.frameFor,
    required this.readSettings,
    required this.writeSettings,
    required this.onVisibilityChanged,
    Schedule? schedule,
  }) : _schedule = schedule ?? Timer.new {
    _listener = _window.addListener(_onEvent);
  }

  final Window _window;
  final NativeShell shell;
  final Schedule _schedule;

  /// The frame for a mode with the current theme, caption and lock.
  final FrameSpec Function(WindowMode) frameFor;
  final Settings Function() readSettings;
  final Future<void> Function(Settings) writeSettings;
  final ValueChanged<bool> onVisibilityChanged;

  late final na.ListenerId _listener;
  WindowMode? _mode;

  /// Bumped on every mode switch: a save or a display placement started
  /// for an older mode never touches the current one.
  int _generation = 0;

  /// Bumped on every display change: only the latest one is placed for.
  int _displayGeneration = 0;
  bool _placing = false;
  bool _disposed = false;

  /// The layout the window was last placed on; a place is saved for it
  /// only while it is still the current one.
  String? _layout;

  /// The displays changed and the window is not yet placed for them (it
  /// is minimized, maximized, snapped or hidden, or the monitors cannot
  /// be read yet): nothing is saved until it is.
  bool _displayPending = false;
  int _retries = 0;
  Timer? _retry;

  /// How often unreadable monitors are asked for again after a display
  /// change, a second apart.
  static const maxRetries = 5;

  /// The user placed the window: saved by the next flush.
  bool _saveRequested = false;

  /// The save asked for comes from a drag: for a window held for a
  /// display change, the layout it is on now is the one it is saved for.
  bool _savedFromDrag = false;

  FrameSpec? _frame;

  /// Whether the dashboard is maximized (the caption's restore button).
  final maximized = ValueNotifier<bool>(false);

  /// Hover / press of the maximize button, reported by the runner.
  final maxButton = ValueNotifier<CaptionButtonState>(CaptionButtonState.none);

  WindowMode? get mode => _mode;
  bool get isVisible => _window.isVisible;

  /// Hidden by the user to the tray ([hide]); not the short hide of a
  /// mode switch.
  bool get trayHidden => _trayHidden && !_window.isVisible;
  bool _trayHidden = false;

  /// A mode switch is placing the window ([place]).
  bool get switching => _placing;

  /// Called when the window is asked to close; the app decides between
  /// widget mode and quitting.
  VoidCallback? onClose;

  /// Puts the (hidden) window into mode [m]: frame, flags and place, but
  /// does not show it. The app shows it with [show] once the first frame of
  /// [m] is drawn at the new size, so neither a dashboard squeezed into the
  /// widget's bounds nor a widget with a title bar is ever on screen.
  Future<void> place(WindowMode m) async {
    if (_mode == m) return;
    // Keep a placement the user just made in the mode being left.
    await flushBounds();
    if (_disposed) return;
    ++_generation;
    _placing = true;
    try {
      // Hidden for the switch only: not a tray hide, so the app stays
      // "visible" (no paused UI, no auto-install).
      if (_window.isVisible) _window.hide();
      // The runner owns the frame (styles, DWM attributes, hit testing,
      // size limits). nativeapi's frameless/transparent switches are not
      // used: their DWM state outlived the widget and made the dashboard
      // flicker while resized.
      _mode = m;
      await _applyFrame(force: true);
      final geo = await shell.geometry();
      if (_disposed || _mode != m) return;
      if (geo != null && geo.usable) {
        final key = geo.layoutKey;
        await shell.placeVisible(
          targetVisible(m, geo.monitors, key, readSettings()),
        );
        _layout = key;
        _cancelDisplayPending();
      } else {
        // No monitors to place against yet: left where it is, placed once
        // they can be read.
        _displayChanged();
      }
      if (m == WindowMode.widget) {
        // A dashboard left snapped or maximized: Windows would show the
        // widget at the dashboard's restore rect otherwise.
        await shell.syncPlacement();
        await applyPin(readSettings().widgetPin);
        maximized.value = false;
      } else {
        _window.isAlwaysOnBottom = false;
        _window.isAlwaysOnTop = false;
        _window.title = '토큰모리';
      }
    } finally {
      _placing = false;
    }
  }

  /// Sends the current mode's frame to the runner when it changed (theme,
  /// caption layout, widget lock, edge snapping).
  Future<void> refreshFrame() => _applyFrame();

  Future<void> _applyFrame({bool force = false}) async {
    final m = _mode;
    if (m == null) return;
    final spec = frameFor(m);
    if (!force && spec == _frame) return;
    _frame = spec;
    await shell.setFrame(spec, force: force);
  }

  void minimize() => unawaited(shell.minimize());

  void toggleMaximize() {
    if (_mode != WindowMode.dashboard) return;
    unawaited(shell.toggleMaximize());
  }

  /// From the runner (WM_SIZE).
  void onMaximizedChanged(bool value) {
    maximized.value = _mode == WindowMode.dashboard && value;
    // Back to normal: a placement held while maximized is made now.
    if (!value && _displayPending) unawaited(_relayout(_displayGeneration));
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

  /// Shows the window, first placed for the displays as they are now
  /// when they changed while it was hidden (or it hangs off them).
  Future<void> show() async {
    _trayHidden = false;
    final m = _mode;
    if (m != null && !_window.isVisible) {
      final gen = _generation;
      await _settleHidden(m);
      if (_disposed || gen != _generation) return;
    }
    if (_mode == WindowMode.widget) {
      _window.showInactive();
      unawaited(applyPin(readSettings().widgetPin));
    } else {
      if (_window.isMinimized) _window.restore();
      _window.show();
      _window.focus();
    }
    onVisibilityChanged(true);
  }

  /// Before showing the hidden window: placed for a display change it
  /// missed, else kept within the work areas. A maximized or minimized
  /// dashboard is Windows' to bring back.
  Future<void> _settleHidden(WindowMode m) async {
    final geo = await shell.geometry();
    if (_disposed || _mode != m || geo == null || !geo.usable) return;
    final w = geo.window;
    if (w.maximized || w.minimized) return;
    final key = geo.layoutKey;
    final Rect to;
    if (_displayPending || key != _layout) {
      to = targetVisible(
        m,
        geo.monitors,
        key,
        readSettings(),
        current: readSettings().layoutBounds[key]?[m.name] == null
            ? w.visibleRect
            : null,
      );
    } else {
      final mon = geo.monitors[monitorIndexFor(w.visibleRect, geo.monitors)];
      to = fitVisible(
        w.visibleRect.topLeft,
        w.visibleRect.size / mon.scale,
        m,
        mon,
      );
    }
    if (_movedFrom(w.visibleRect, to)) await shell.placeVisible(to);
    _layout = key;
    _cancelDisplayPending();
  }

  /// After a placement failed: the window shown at the default place of
  /// its mode on the primary monitor, or wherever it is when even that
  /// cannot be worked out.
  Future<void> showAtDefault() async {
    final m = _mode;
    try {
      final geo = await shell.geometry();
      if (m != null && geo != null && geo.usable && !_disposed) {
        await shell.placeVisible(
          targetVisible(m, geo.monitors, geo.layoutKey, const Settings()),
        );
      }
    } on Object catch (e) {
      stderr.writeln('window: default place not set: $e');
    }
    if (_disposed) return;
    await shell.show();
    onVisibilityChanged(true);
  }

  void hide() {
    _trayHidden = true;
    _window.hide();
    onVisibilityChanged(false);
  }

  void toggleVisible() => isVisible ? hide() : unawaited(show());

  /// Moves the widget with the pointer, unless its position is locked.
  void startDragging() {
    if (_mode == WindowMode.widget && readSettings().widgetLocked) return;
    _window.startDragging();
  }

  void _onEvent(WindowEvent e) {
    switch (e) {
      case WindowCloseRequestedEvent():
        e.request.cancel();
        final cb = onClose;
        if (cb != null) {
          cb();
        } else {
          unawaited(place(WindowMode.widget).then((_) => show()));
        }
      case WindowMinimizedEvent():
        onVisibilityChanged(false);
      case WindowRestoredEvent():
        onVisibilityChanged(true);
        if (_displayPending) unawaited(_relayout(_displayGeneration));
      default:
        break;
    }
  }

  /// From the runner: the user dragged or resized the window ([loop]: in a
  /// move-size loop), or moved it with the keyboard (Windows key + arrows).
  void onUserPlaced({required bool loop}) {
    if (_disposed || _mode == null || _placing) return;
    if (_displayPending && !loop) {
      // A keyboard restore or move of a window held for a display change
      // (maximized or snapped then): placed for the new displays first.
      unawaited(_relayout(_displayGeneration));
      return;
    }
    // A drag is the user's place, on whatever layout is current, once the
    // window is normal (checked when saved).
    if (loop) _savedFromDrag = true;
    _saveRequested = true;
    unawaited(flushBounds());
  }

  /// "크기 초기화": the widget back to its default size, its card's top
  /// left kept, saved at once.
  Future<void> resetWidgetSize() async {
    if (_mode != WindowMode.widget || _disposed) return;
    final gen = _generation;
    final geo = await shell.geometry();
    if (_disposed || gen != _generation || geo == null || !geo.usable) return;
    final v = geo.window.visibleRect;
    final mon = geo.monitors[monitorIndexFor(v, geo.monitors)];
    await shell.placeVisible(
      fitVisible(v.topLeft, Size.zero, WindowMode.widget, mon),
    );
    if (_disposed || gen != _generation) return;
    _saveRequested = true;
    await flushBounds();
  }

  /// Writes a pending placement now (before a mode switch and on quit).
  /// One at a time: a mode switch waits for a write still asking the
  /// runner, so the next mode's place is never saved for the previous one.
  Future<void> flushBounds() {
    final next = (_flushing ?? Future<void>.value()).then((_) => _flush());
    _flushing = next;
    return next.whenComplete(() {
      if (identical(_flushing, next)) _flushing = null;
    });
  }

  Future<void>? _flushing;

  Future<void> _flush() async {
    if (!_saveRequested) return;
    _saveRequested = false;
    final drag = _savedFromDrag;
    _savedFromDrag = false;
    final m = _mode;
    if (m == null || _disposed) return;
    final gen = _generation;
    final geo = await shell.geometry();
    // Switched or closed meanwhile: the window is no longer that mode's.
    if (gen != _generation || _mode != m || _disposed) return;
    if (geo == null || !geo.usable) return;
    final w = geo.window;
    // Minimized, maximized or snapped: Windows' arrangement, not a place
    // of its own (it comes back at its last normal rect, as Windows does
    // when unsnapping). Hidden: nothing the user sees.
    if (!w.visible || w.managed) return;
    final key = geo.layoutKey;
    if (_displayPending) {
      // Not yet placed for new displays: only a drag of the normal window
      // is the user's, on the layout it is on now.
      if (!drag) return;
      _layout = key;
      _cancelDisplayPending();
    }
    if (key != _layout) {
      // The displays changed under the window: Windows moved it, the user
      // did not. Nothing is saved; it is placed for the new layout.
      _displayChanged();
      return;
    }
    final s = readSettings();
    await writeSettings(
      s.copyWith(
        // The pre-0.3.6 rect has served once a place is saved this way.
        bounds: {...s.bounds}..remove(m.name),
        layoutBounds: rememberLayoutBounds(
          s.layoutBounds,
          key,
          m.name,
          placeOf(w.visibleRect, geo.monitors).toList(),
        ),
      ),
    );
  }

  /// The runner reports a change of the monitors (count, place,
  /// resolution, scale, work area). The window goes back to where the user
  /// put it on this layout, if it was ever placed on it.
  void onDisplayChanged() {
    if (_disposed) return;
    _displayChanged();
  }

  void _displayChanged() {
    _saveRequested = false;
    _displayPending = true;
    _retries = 0;
    _retry?.cancel();
    unawaited(_relayout(++_displayGeneration));
  }

  void _cancelDisplayPending() {
    _displayPending = false;
    _retry?.cancel();
    _retry = null;
  }

  Future<void> _relayout(int dgen) async {
    final m = _mode;
    if (m == null || _disposed) return;
    final gen = _generation;
    final geo = await shell.geometry();
    if (dgen != _displayGeneration ||
        gen != _generation ||
        _mode != m ||
        _disposed ||
        !_displayPending) {
      return;
    }
    if (geo == null || !geo.usable) {
      // Monitors still being reconfigured: the last layout stays, nothing
      // is saved; asked again a little later, a few times.
      if (_retries++ < maxRetries) {
        _retry?.cancel();
        _retry = _schedule(const Duration(seconds: 1), () {
          unawaited(_relayout(dgen));
        });
      }
      return;
    }
    final w = geo.window;
    // Minimized, maximized, snapped or hidden: held until it is normal and
    // shown again (onMaximizedChanged, a restore, show).
    if (!w.visible || w.managed) return;
    final key = geo.layoutKey;
    final s = readSettings();
    // Placed on this layout before: there. Otherwise where Windows put it,
    // at the size the user last chose.
    final to = targetVisible(
      m,
      geo.monitors,
      key,
      s,
      current: s.layoutBounds[key]?[m.name] == null ? w.visibleRect : null,
    );
    if (_movedFrom(w.visibleRect, to)) await shell.placeVisible(to);
    if (dgen != _displayGeneration || gen != _generation || _disposed) return;
    _layout = key;
    _cancelDisplayPending();
  }

  static bool _movedFrom(Rect a, Rect b) =>
      (a.left - b.left).abs() > 1 ||
      (a.top - b.top).abs() > 1 ||
      (a.width - b.width).abs() > 1 ||
      (a.height - b.height).abs() > 1;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _retry?.cancel();
    _window.removeListener(_listener);
    maximized.dispose();
  }
}

/// Logs that window modes are unavailable (no native window).
void logNoWindow() =>
    stderr.writeln('window: app window not found; staying in dashboard mode');
