import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:window_manager/window_manager.dart';

import '../settings.dart';
import 'native_shell.dart';

const widgetSize = Size(320, 120);
const widgetMinSize = Size(240, 90);
// Twice the first 640x240; the runner also keeps it within the monitor's
// work area.
const widgetMaxSize = Size(1280, 480);
const widgetAspect = 320 / 120;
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
/// With [keepAspect] (the widget) it is shrunk by one factor, so its
/// proportions and round rings stay as they are.
Rect? fitToWorkAreas(
  Rect r,
  Iterable<Rect> workAreas, {
  bool keepAspect = false,
}) {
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
  double w, h;
  if (keepAspect) {
    final k = [
      1.0,
      area.width / r.width,
      area.height / r.height,
    ].reduce((a, b) => a < b ? a : b);
    w = r.width * k;
    h = r.height * k;
  } else {
    w = r.width;
    h = r.height;
  }
  // The scaled side can land a hair over the area (1047 * (960 / 1047)).
  w = math.min(w, area.width);
  h = math.min(h, area.height);
  final left = r.left
      .clamp(area.left, math.max(area.left, area.right - w))
      .toDouble();
  final top = r.top
      .clamp(area.top, math.max(area.top, area.bottom - h))
      .toDouble();
  return Rect.fromLTWH(left, top, w, h);
}

/// The widget back at its default size ([widgetSize]), its top left
/// corner kept where possible, fully inside a work area: the one the
/// widget overlapped most before, or the nearest one when it was on none
/// (a monitor since removed).
Rect resetWidgetRect(Rect current, Iterable<Rect> workAreas) {
  final r = Rect.fromLTWH(
    current.left,
    current.top,
    widgetSize.width,
    widgetSize.height,
  );
  final area = _areaFor(current, workAreas);
  if (area == null) return r;
  // Into that area first, so the fit below keeps it there (and shrinks it
  // only when the area is smaller than the widget).
  final moved = Rect.fromLTWH(
    r.left.clamp(area.left, math.max(area.left, area.right - r.width)),
    r.top.clamp(area.top, math.max(area.top, area.bottom - r.height)),
    r.width,
    r.height,
  );
  return fitToWorkAreas(moved, [area], keepAspect: true) ?? moved;
}

/// The work area [r] overlaps most, or the nearest one when it is on none
/// (a monitor since removed); null without work areas.
Rect? _areaFor(Rect r, Iterable<Rect> workAreas) {
  Rect? area;
  var best = 0.0;
  for (final a in workAreas) {
    final o = a.intersect(r);
    if (o.width <= 0 || o.height <= 0) continue;
    if (o.width * o.height > best) {
      best = o.width * o.height;
      area = a;
    }
  }
  if (area != null) return area;
  var nearest = double.infinity;
  for (final a in workAreas) {
    final d = (a.center - r.center).distance;
    if (d < nearest) {
      nearest = d;
      area = a;
    }
  }
  return area;
}

/// Where the window in mode [m], now at [current], goes after the
/// displays changed (or when shown): at the size [want] the user chose,
/// the widget's width within its limits in its proportions and the
/// dashboard never below its minimum, both shrunk to the work area when
/// it is smaller; fully inside the work area it is on (the one it
/// overlaps most, or the nearest), its top left kept where it can be.
Rect settleRect(
  Rect current,
  Size want,
  WindowMode m,
  Iterable<Rect> workAreas,
) {
  final Size size;
  if (m == WindowMode.widget) {
    final w = want.width.isFinite
        ? want.width.clamp(widgetMinSize.width, widgetMaxSize.width).toDouble()
        : widgetSize.width;
    size = Size(w, w / widgetAspect);
  } else {
    size = Size(
      math.max(want.width, dashboardMinSize.width),
      math.max(want.height, dashboardMinSize.height),
    );
  }
  final r = Rect.fromLTWH(current.left, current.top, size.width, size.height);
  final area = _areaFor(r, workAreas);
  if (area == null) return r;
  final moved = Rect.fromLTWH(
    r.left.clamp(area.left, math.max(area.left, area.right - r.width)),
    r.top.clamp(area.top, math.max(area.top, area.bottom - r.height)),
    r.width,
    r.height,
  );
  return fitToWorkAreas(moved, [area], keepAspect: m == WindowMode.widget) ??
      moved;
}

/// Whether the window is somewhere else than where a mode switch put it
/// ([placed]), beyond rounding to physical pixels.
bool movedSince(Rect placed, Rect now) =>
    (placed.left - now.left).abs() > 1 ||
    (placed.top - now.top).abs() > 1 ||
    (placed.width - now.width).abs() > 1 ||
    (placed.height - now.height).abs() > 1;

/// The widget's size from saved bounds `[x, y, w, h]`: the saved width
/// within [widgetMinSize]..[widgetMaxSize], the height from
/// [widgetAspect]. The default size when nothing usable is saved.
Size widgetSizeFrom(List<double>? b) {
  if (b == null || b.length < 4 || !b[2].isFinite || b[2] <= 0) {
    return widgetSize;
  }
  final w = b[2].clamp(widgetMinSize.width, widgetMaxSize.width).toDouble();
  return Size(w, w / widgetAspect);
}

/// Whether the window's rect in mode [m] is saved: not while minimized,
/// and not for a dashboard that is maximized or snapped (arranged: vertical,
/// half or quarter screen), which comes back at its last normal rect, as
/// Windows does when unsnapping.
bool keepsBounds(
  WindowMode m, {
  required bool maximized,
  required bool arranged,
  required bool minimized,
}) => !minimized && (m != WindowMode.dashboard || (!maximized && !arranged));

/// One monitor as a display layout key sees it: its rect in the app's
/// logical screen space, its scale factor, whether it is the primary.
typedef MonitorShape = ({Rect frame, double scale, bool primary});

/// A key for the arrangement of the monitors: how many there are, where
/// they are, their sizes in physical pixels and their scale factors.
/// Nothing that names a monitor or the PC. The same arrangement gives the
/// same key in any order; another resolution, scale or arrangement (a
/// monitor turned off, a laptop docked) another key. The work areas are
/// not part of it: moving the taskbar keeps the layout.
String layoutKeyOf(Iterable<MonitorShape> monitors) {
  final list = monitors.toList()
    ..sort((a, b) {
      final x = a.frame.left.compareTo(b.frame.left);
      return x != 0 ? x : a.frame.top.compareTo(b.frame.top);
    });
  return [
    for (final m in list)
      '${m.frame.left.round()},${m.frame.top.round()},'
          '${(m.frame.width * m.scale).round()}x'
          '${(m.frame.height * m.scale).round()}'
          '@${(m.scale * 100).round()}${m.primary ? 'p' : ''}',
  ].join(';');
}

/// [layouts] with [mode]'s rect [b] saved for the layout [key], that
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

/// Switches the single app window between dashboard and widget mode,
/// applies the widget pin and remembers bounds per mode.
class WindowController {
  WindowController(
    this._window, {
    required this.shell,
    required this.frameFor,
    required this.readSettings,
    required this.writeSettings,
    required this.onVisibilityChanged,
    Iterable<Rect> Function()? workAreas,
    Rect? Function()? primaryWorkArea,
    String Function()? layoutKey,
  }) : _workAreas = workAreas ?? _displayWorkAreas,
       _primaryArea = primaryWorkArea ?? _displayPrimaryWorkArea,
       _layoutKey = layoutKey ?? _displayLayoutKey {
    _listener = _window.addListener(_onEvent);
  }

  static Iterable<Rect> _displayWorkAreas() => [
    for (final d in na.DisplayManager.instance.getAll()) d.workArea.toRect(),
  ];
  static Rect? _displayPrimaryWorkArea() =>
      na.DisplayManager.instance.getPrimary()?.workArea.toRect();
  static String _displayLayoutKey() => layoutKeyOf([
    for (final d in na.DisplayManager.instance.getAll())
      (
        frame: Rect.fromLTWH(
          d.position.x,
          d.position.y,
          d.size.width,
          d.size.height,
        ),
        scale: d.scaleFactor,
        primary: d.isPrimary,
      ),
  ]);

  /// The monitors' work areas and the primary's (tests pass their own).
  final Iterable<Rect> Function() _workAreas;
  final Rect? Function() _primaryArea;

  /// The current display layout's key ([layoutKeyOf]).
  final String Function() _layoutKey;

  /// The layout the window was last placed on; a rect is saved for it
  /// only while it is still the current one.
  String? _layout;

  final Window _window;
  final NativeShell shell;

  /// The frame for a mode with the current theme, caption and lock.
  final FrameSpec Function(WindowMode) frameFor;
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

  /// The displays changed: moves until the window is placed for the new
  /// layout are Windows', not the user's, and are not saved.
  bool _settling = false;
  Timer? _relayoutTimer;
  Timer? _settleEnd;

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

  /// A mode switch is placing the window ([place]) or settling after it.
  bool get switching => _transitioning;

  /// Called when the window is asked to close; the app decides between
  /// widget mode and quitting.
  VoidCallback? onClose;

  /// Puts the (hidden) window into mode [m]: frame, flags and bounds, but
  /// does not show it. The app shows it with [show] once the first frame of
  /// [m] is drawn at the new size, so neither a dashboard squeezed into the
  /// widget's bounds nor a widget with a title bar is ever on screen.
  Future<void> place(WindowMode m) async {
    if (_mode == m) return;
    // Keep a placement the user just made in the mode being left.
    await flushBounds();
    final gen = ++_generation;
    Rect? placed;
    _transitioning = true;
    _transitionEnd?.cancel();
    try {
      // Hidden for the switch only: not a tray hide, so the app stays
      // "visible" (no paused UI, no auto-install).
      if (_window.isVisible) _window.hide();
      final s = readSettings();
      _layout = _layoutKey();
      final saved = _savedRect(s, m);
      // The runner owns the frame (styles, DWM attributes, hit testing,
      // size limits). nativeapi's frameless/transparent switches are not
      // used: their DWM state outlived the widget and made the dashboard
      // flicker while resized.
      _mode = m;
      await _applyFrame(force: true);
      if (m == WindowMode.widget) {
        _window.bounds = (saved ?? _defaultWidgetRect()).toNative();
        // A dashboard left snapped or maximized: Windows would show the
        // widget at the dashboard's restore rect otherwise.
        await shell.syncPlacement();
        await applyPin(s.widgetPin);
      } else {
        _window.isAlwaysOnBottom = false;
        _window.isAlwaysOnTop = false;
        _window.bounds = (saved ?? _centered(dashboardSize)).toNative();
      }
      // Where the switch put it, read back (Windows may have adjusted it).
      placed = _window.bounds.toRect();
      if (m == WindowMode.dashboard) {
        _window.title = '토큰모리';
      }
      if (m == WindowMode.widget) maximized.value = false;
    } finally {
      // Moves caused by the switch itself are not user placements.
      _transitionEnd = Timer(const Duration(milliseconds: 600), () {
        if (gen != _generation) return;
        _transitioning = false;
        // A move or resize the user made during the switch was ignored
        // above; keep it now.
        final at = placed;
        if (at != null &&
            !_disposed &&
            _mode == m &&
            movedSince(at, _window.bounds.toRect())) {
          _scheduleBoundsSave();
        }
      });
    }
  }

  /// Sends the current mode's frame to the runner when it changed (theme,
  /// caption layout, widget lock).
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
    _trayHidden = false;
    final m = _mode;
    if (m != null && !_window.isVisible && !_window.isMaximized) {
      // The displays may have changed while it was hidden: never shown
      // off them or larger than they are.
      final now = _window.bounds.toRect();
      final to = settleRect(now, now.size, m, _workAreas());
      if (movedSince(to, now)) _window.bounds = to.toNative();
    }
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
    _trayHidden = true;
    _window.hide();
    onVisibilityChanged(false);
  }

  void toggleVisible() => isVisible ? hide() : show();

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
    if (_transitioning || _settling || m == null || _disposed) return;
    _saveBounds?.cancel();
    _pendingSaveMode = m;
    final gen = _generation;
    _saveBounds = Timer(const Duration(milliseconds: 500), () {
      if (gen != _generation || _mode != m) return;
      unawaited(flushBounds());
    });
  }

  /// "크기 초기화": the widget back to its default size, saved at once.
  Future<void> resetWidgetSize() async {
    if (_mode != WindowMode.widget || _disposed) return;
    _window.bounds = resetWidgetRect(
      _window.bounds.toRect(),
      _workAreas(),
    ).toNative();
    _scheduleBoundsSave();
    await flushBounds();
  }

  /// Writes a pending placement now (before a mode switch and on quit).
  /// One at a time: a mode switch waits for a write still asking the
  /// runner, so the next mode's rect is never saved for the previous one.
  Future<void> flushBounds() {
    final next = (_flushing ?? Future<void>.value()).then((_) => _flush());
    _flushing = next;
    return next.whenComplete(() {
      if (identical(_flushing, next)) _flushing = null;
    });
  }

  Future<void>? _flushing;

  Future<void> _flush() async {
    final m = _pendingSaveMode;
    _saveBounds?.cancel();
    _saveBounds = null;
    _pendingSaveMode = null;
    if (m == null || m != _mode || _disposed) return;
    final gen = _generation;
    final arranged = m == WindowMode.dashboard && await shell.windowArranged();
    // Switched or closed meanwhile: the window is no longer that mode's.
    if (gen != _generation || _mode != m || _disposed) return;
    if (!keepsBounds(
      m,
      maximized: _window.isMaximized,
      arranged: arranged,
      minimized: _window.isMinimized,
    )) {
      return;
    }
    final layout = _layoutKey();
    if (_settling) return;
    if (layout != _layout) {
      // The displays changed under the window (a monitor turned off, a new
      // resolution or scale): Windows moved it, the user did not. Nothing
      // is saved; it is placed for the new layout.
      onDisplayChanged();
      return;
    }
    final r = _window.bounds.toRect();
    final b = [r.left, r.top, r.width, r.height];
    final s = readSettings();
    await writeSettings(
      s.copyWith(
        bounds: {...s.bounds, m.name: b},
        layoutBounds: rememberLayoutBounds(s.layoutBounds, layout, m.name, b),
      ),
    );
  }

  /// The runner reports a change of the displays (monitors, resolution,
  /// scale, work area). Once they settle the window goes back to where
  /// the user put it on this layout, if it was ever placed on it.
  void onDisplayChanged() {
    if (_disposed) return;
    _saveBounds?.cancel();
    _saveBounds = null;
    _pendingSaveMode = null;
    _settling = true;
    _settleEnd?.cancel();
    _relayoutTimer?.cancel();
    _relayoutTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_relayout()),
    );
  }

  Future<void> _relayout() async {
    final m = _mode;
    if (m == null || _disposed) return;
    final gen = _generation;
    try {
      // A maximized or snapped dashboard is Windows' to arrange.
      if (m == WindowMode.dashboard &&
          (_window.isMaximized ||
              _window.isMinimized ||
              await shell.windowArranged())) {
        return;
      }
      if (gen != _generation || _mode != m || _disposed) return;
      final s = readSettings();
      final saved = s.layoutBounds[_layoutKey()]?[m.name];
      final now = _window.bounds.toRect();
      // Placed on this layout before: there. Otherwise where Windows put
      // it, at the size the user last chose.
      final from = saved != null
          ? Rect.fromLTWH(saved[0], saved[1], saved[2], saved[3])
          : now;
      final chosen = s.bounds[m.name];
      final want = saved != null
          ? from.size
          : chosen != null
          ? Size(chosen[2], chosen[3])
          : now.size;
      final to = settleRect(from, want, m, _workAreas());
      if (movedSince(to, now)) _window.bounds = to.toNative();
    } finally {
      if (gen == _generation && !_disposed) {
        _layout = _layoutKey();
        // The move just made is not the user's either.
        _settleEnd?.cancel();
        _settleEnd = Timer(const Duration(milliseconds: 600), () {
          _settling = false;
        });
      }
    }
  }

  Rect? _savedRect(Settings s, WindowMode m) {
    final b = s.layoutBounds[_layout]?[m.name] ?? s.bounds[m.name];
    if (b == null) return null;
    return _fitSaved(b, m);
  }

  /// Saved bounds [b] of mode [m], in its size limits and inside a work
  /// area; null when on none.
  Rect? _fitSaved(List<double> b, WindowMode m) {
    final size = m == WindowMode.widget
        ? widgetSizeFrom(b)
        : Size(
            b[2] < dashboardMinSize.width ? dashboardSize.width : b[2],
            b[3] < dashboardMinSize.height ? dashboardSize.height : b[3],
          );
    return fitToWorkAreas(
      Rect.fromLTWH(b[0], b[1], size.width, size.height),
      _workAreas(),
      keepAspect: m == WindowMode.widget,
    );
  }

  Rect _primaryWorkArea() {
    return _primaryArea() ?? const Rect.fromLTWH(0, 0, 1280, 720);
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
    _relayoutTimer?.cancel();
    _settleEnd?.cancel();
    _window.removeListener(_listener);
    maximized.dispose();
  }
}

/// Logs that window modes are unavailable (no native window).
void logNoWindow() =>
    stderr.writeln('window: app window not found; staying in dashboard mode');
