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
  SavedPlace? best;
  // The highest seq; among equal ones (saved before it) the latest layout.
  for (final l in layouts.values.toList().reversed) {
    final p = SavedPlace.fromList(l[mode]);
    if (p != null && (best == null || p.seq > best.seq)) best = p;
  }
  return best;
}

/// A rect of the logical screen space windows had before 0.3.6
/// (nativeapi's: the primary monitor at its physical origin, the others
/// laid out by an estimate that can overlap it with mixed scales), as the
/// physical point of its top left, when its centre is on the primary
/// monitor, the only part of that space that is exact (the window is
/// then kept inside it). Null elsewhere: such a rect is not trusted.
Offset? legacyOnPrimary(Rect r, List<MonitorInfo> monitors) {
  final m = monitors[primaryIndex(monitors)];
  final logical = Rect.fromLTWH(
    m.frame.left / m.scale,
    m.frame.top / m.scale,
    m.frame.width / m.scale,
    m.frame.height / m.scale,
  );
  if (!logical.contains(r.center)) return null;
  return m.frame.topLeft + (r.topLeft - logical.topLeft) * m.scale;
}

/// The dashboard's invisible sizing border, in logical px, on the left,
/// right and bottom of a window rect saved before 0.3.6.
const legacyDashboardBorder = 7.0;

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
    final r = fitVisible(
      own.rect.topLeft + mon.frame.topLeft,
      own.logicalSize,
      m,
      mon,
    );
    // The widget's height follows from its width up to the rounding of its
    // insets: the height saved with that width is kept, so a widget left on
    // an edge comes back on it.
    final h = own.rect.height;
    if (m == WindowMode.widget &&
        r.width == own.rect.width &&
        h != r.height &&
        (h - r.height).abs() <= 2 &&
        h <= mon.work.height) {
      final top = r.top.clamp(mon.work.top, mon.work.bottom - h).toDouble();
      return Rect.fromLTWH(r.left, top, r.width, h);
    }
    return r;
  }
  final recent = recentPlace(s.layoutBounds, m.name);
  final old = recent == null ? s.bounds[m.name] : null;
  final legacy = old != null && old.length == 4 && old[2] > 0 && old[3] > 0
      ? (m == WindowMode.dashboard
            // The visible frame inside that window rect.
            ? Rect.fromLTWH(
                old[0] + legacyDashboardBorder,
                old[1],
                old[2] - 2 * legacyDashboardBorder,
                old[3] - legacyDashboardBorder,
              )
            : Rect.fromLTWH(old[0], old[1], old[2], old[3]))
      : null;
  final Size want;
  if (recent != null) {
    want = recent.logicalSize;
  } else if (legacy != null) {
    // A window rect then: the widget's card is inset in it.
    want = m == WindowMode.widget
        ? Size(legacy.width * (1 - 2 * widgetInsetRatio), 0)
        : legacy.size;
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
  final at = legacy == null ? null : legacyOnPrimary(legacy, monitors);
  if (legacy != null && at != null) {
    final mon = monitors[primaryIndex(monitors)];
    final inset = m == WindowMode.widget
        ? legacy.width * widgetInsetRatio * mon.scale
        : 0.0;
    return fitVisible(at + Offset(inset, inset), want, m, mon);
  }
  final mon = monitors[primaryIndex(monitors)];
  final size = visibleLogicalSize(want, m) * mon.scale;
  final work = mon.work;
  final place = m == WindowMode.widget
      ? Offset(
          work.right - size.width - 28 * mon.scale,
          work.bottom - size.height - 28 * mon.scale,
        )
      : work.center - Offset(size.width / 2, size.height / 2);
  return fitVisible(place, want, m, mon);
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

/// What placement the window still needs.
enum _Need {
  /// Its mode's place: saved for this layout, else the last chosen on
  /// another, before 0.3.6, or the default (a mode switch, start-up).
  initial,

  /// The displays changed: back to its place on this layout, else kept
  /// where Windows put it at the size last chosen.
  relocate,

  /// Only kept fully inside the nearest work area (shown again, or when
  /// the others kept failing).
  fit,
}

/// Switches the single app window between dashboard and widget mode,
/// applies the widget pin and remembers its place per display layout.
///
/// Who moved the window is the runner's to say, not a matter of time:
/// only a drag or resize by the user (a move-size loop) or a move with the
/// Windows key held ("userPlaced", with the monitors and the window as the
/// user left them) and the user's own commands (a size reset) are saved.
/// Windows moving it after a display change, and every placement of the
/// controller's own, never are.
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

  /// Bumped on every mode switch and every display change: a placement
  /// worked out for an older one never counts for the current one.
  int _generation = 0;
  bool _placing = false;
  bool _disposed = false;

  /// The placement the window still needs (null: none).
  _Need? _need;

  /// The one placement under way, for [_settlingGen].
  Future<void>? _settling;
  int _settlingGen = -1;

  int _retries = 0;
  Timer? _retry;

  /// How often a placement that could not be made (monitors unreadable,
  /// the target gone) is tried again, a second apart; then the window is
  /// only kept inside the nearest work area.
  static const maxRetries = 5;

  /// Writes of places, one at a time, in order.
  Future<void> _writes = Future<void>.value();

  /// Bumped by [forgetPlaces]: a place queued before it is not written.
  int _epoch = 0;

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
      if (_disposed || _mode != m) return;
      _need = _Need.initial;
      _retries = 0;
      // Placed now when the monitors can be read; otherwise retried, and
      // the place still worked out from what is saved when it is shown.
      await _settle(showing: true);
      if (_disposed || _mode != m) return;
      if (m == WindowMode.widget) {
        // A dashboard left snapped or maximized: Windows would show the
        // widget at the dashboard's restore rect otherwise.
        await shell.syncPlacement();
        await applyPin(readSettings().widgetPin);
        if (!_disposed) maximized.value = false;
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
    if (_disposed) return;
    maximized.value = _mode == WindowMode.dashboard && value;
  }

  /// From the runner: the window is back to normal from minimized,
  /// maximized or snapped, however that happened. A placement held while
  /// Windows arranged it is made now.
  void onWindowNormal() {
    if (_disposed || _need == null) return;
    unawaited(_settle());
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

  /// Shows the window, first placed for the displays as they are now:
  /// at the place it still needs, else kept inside the nearest work area.
  Future<void> show() async {
    _trayHidden = false;
    if (_mode != null && !_window.isVisible) {
      await _settle(showing: true);
      // A display change meanwhile is placed for by its own settling; the
      // window is shown either way.
      if (_disposed) return;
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
      default:
        break;
    }
  }

  /// From the runner: the user's drag or resize ended, or the user moved
  /// the window with the Windows key. What is saved is exactly where the
  /// user left it ([UserPlacement.geometry], read by the runner then),
  /// whatever happens before the write.
  void onUserPlaced(UserPlacement p) {
    if (_disposed || _mode == null || _placing) return;
    final geo = p.geometry;
    if (!p.moved || geo == null || !geo.usable) {
      // A drag that ended where it began, or nothing readable: a
      // placement held during it is made now.
      if (_need != null) unawaited(_settle());
      return;
    }
    final w = geo.window;
    // Snapped, maximized or minimized by it: Windows' arrangement, not a
    // place of its own; a held placement waits for it to be normal.
    if (!w.visible || w.managed) return;
    // The user's place on the displays as they are: nothing of ours is
    // needed any more.
    _need = null;
    _retry?.cancel();
    _save(_mode!, geo);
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
    final after = await shell.geometry();
    if (_disposed || gen != _generation || after == null) return;
    _save(WindowMode.widget, after);
    await flushBounds();
  }

  /// Writes [geo]'s window as [m]'s place on its layout, after the writes
  /// before it.
  void _save(WindowMode m, WindowGeometry geo) {
    final key = geo.layoutKey;
    final at = placeOf(geo.window.visibleRect, geo.monitors);
    final epoch = _epoch;
    _writes = _writes.then((_) async {
      if (_disposed || epoch != _epoch) return;
      final s = readSettings();
      final seq = (recentPlace(s.layoutBounds, m.name)?.seq ?? 0) + 1;
      final place = SavedPlace(at.monitor, at.rect, at.dpi, seq).toList();
      await writeSettings(
        s.copyWith(
          // The pre-0.3.6 rect has served once a place is saved this way.
          bounds: {...s.bounds}..remove(m.name),
          layoutBounds: rememberLayoutBounds(
            s.layoutBounds,
            key,
            m.name,
            place,
          ),
        ),
      );
    });
  }

  /// "창 위치 초기화": every saved place forgotten, including ones still
  /// queued, and the window put at its default place (not saved).
  Future<void> forgetPlaces() async {
    ++_epoch;
    _writes = _writes.then((_) async {
      if (_disposed) return;
      await writeSettings(
        readSettings().copyWith(bounds: const {}, layoutBounds: const {}),
      );
    });
    await flushBounds();
    if (_disposed || _mode == null) return;
    ++_generation;
    _need = _Need.initial;
    _retries = 0;
    await _settle();
  }

  /// Waits for the places being written (before a mode switch and on
  /// quit).
  Future<void> flushBounds() async {
    Future<void> w;
    do {
      w = _writes;
      await w;
    } while (!identical(w, _writes));
  }

  /// The runner reports a change of the monitors (count, place,
  /// resolution, scale, work area, or monitors it could not read). The
  /// window goes back to where the user put it on this layout, if it was
  /// ever placed on it.
  void onDisplayChanged() {
    if (_disposed) return;
    ++_generation;
    // A mode's first placement still to be made stays that.
    if (_need != _Need.initial) _need = _Need.relocate;
    _retries = 0;
    unawaited(_settle());
  }

  /// Makes the placement the window needs, once per generation at a time.
  /// [showing]: it is about to be shown (or placed for a mode switch), so
  /// a hidden window is placed too, and one that needs nothing is kept
  /// inside the nearest work area.
  Future<void> _settle({bool showing = false}) {
    final gen = _generation;
    final running = _settling;
    if (running != null && _settlingGen == gen && !showing) return running;
    final f = _settleOnce(gen, showing);
    _settling = f;
    _settlingGen = gen;
    return f.whenComplete(() {
      if (identical(_settling, f)) _settling = null;
    });
  }

  Future<void> _settleOnce(int gen, bool showing) async {
    final m = _mode;
    if (m == null || _disposed) return;
    final geo = await shell.geometry();
    if (gen != _generation || _mode != m || _disposed) return;
    if (geo == null || !geo.usable) {
      // Monitors still being reconfigured: nothing is placed or saved;
      // asked again a little later.
      if (_need != null || showing) _scheduleRetry();
      return;
    }
    final w = geo.window;
    // Windows' arrangement (snapped, maximized, minimized) or the user's
    // drag under way: held until it is over (onWindowNormal, onUserPlaced).
    // A mode switch places the hidden window regardless: the widget is
    // never arranged, and syncPlacement then drops the dashboard's state.
    if ((w.managed && !_placing) || w.inMoveLoop) return;
    // Hidden by the user: placed when shown.
    if (!w.visible && !showing) return;
    final need = _need ?? (showing ? _Need.fit : null);
    if (need == null) return;
    final key = geo.layoutKey;
    final s = readSettings();
    final Rect to;
    switch (need) {
      case _Need.initial:
        to = targetVisible(m, geo.monitors, key, s);
      case _Need.relocate:
        to = targetVisible(
          m,
          geo.monitors,
          key,
          s,
          current: s.layoutBounds[key]?[m.name] == null ? w.visibleRect : null,
        );
      case _Need.fit:
        final mon = geo.monitors[monitorIndexFor(w.visibleRect, geo.monitors)];
        to = fitVisible(
          w.visibleRect.topLeft,
          w.visibleRect.size / mon.scale,
          m,
          mon,
        );
    }
    var ok = true;
    if (_movedFrom(w.visibleRect, to)) {
      ok = (await shell.placeVisible(to)).ok;
    }
    if (gen != _generation || _mode != m || _disposed) return;
    if (ok) {
      _need = null;
      _retries = 0;
      _retry?.cancel();
    } else {
      _scheduleRetry();
    }
  }

  /// Tries the placement again in a second; after [maxRetries] the window
  /// is only kept inside the nearest work area.
  void _scheduleRetry() {
    if (_disposed) return;
    if (_retries >= maxRetries) {
      if (_need == _Need.fit) return;
      _need = _Need.fit;
      _retries = 0;
    }
    _retries++;
    _retry?.cancel();
    _retry = _schedule(const Duration(seconds: 1), () {
      if (!_disposed) unawaited(_settle(showing: _need == _Need.initial));
    });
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
