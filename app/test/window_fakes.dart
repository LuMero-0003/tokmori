import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/native_shell.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';
import 'package:window_manager/window_manager.dart';

/// nativeapi's side of the window: visibility, minimized, one listener.
/// Where it is and its size are the runner's ([FakeDesk]).
class FakeWindow implements Window {
  FakeWindow(this.desk);

  final FakeDesk desk;
  FutureOr<void> Function(WindowEvent)? listener;

  @override
  bool get isVisible => desk.visible;
  @override
  void hide() => desk.visible = false;
  @override
  void show() => desk.visible = true;
  @override
  void showInactive() => desk.visible = true;
  @override
  void restore() => desk.minimized = false;
  @override
  bool get isMaximized => desk.maximized;
  @override
  bool get isMinimized => desk.minimized;
  @override
  ListenerId addListener(FutureOr<void> Function(WindowEvent) callback) {
    listener = callback;
    return 1;
  }

  @override
  bool removeListener(ListenerId id) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// 100 % monitors by default; [monitor] at another DPI for a scale.
MonitorInfo monitor(Rect frame, {double taskbar = 40, int dpi = 96}) =>
    MonitorInfo(
      frame: frame,
      work: Rect.fromLTRB(
        frame.left,
        frame.top,
        frame.right,
        frame.bottom - taskbar,
      ),
      dpi: dpi,
      primary: frame.topLeft == Offset.zero,
    );

/// The runner and the desktop it reads: monitors, the window's visible
/// rect and state. Placing behaves as the runner does: refused when the
/// target is on no current work area, the dashboard's minimum size (from
/// its frame) applied but never beyond the work area. [gate] holds the
/// geometry answers and [placeGate] the placements (a slow runner).
class FakeDesk extends NativeShell {
  FakeDesk({List<MonitorInfo>? monitors})
    : monitors = monitors ?? [monitor(const Rect.fromLTWH(0, 0, 1920, 1080))];

  List<MonitorInfo> monitors;
  Rect visibleRect = const Rect.fromLTWH(200, 120, 886, 553);
  bool visible = true;
  bool minimized = false;
  bool maximized = false;
  bool arranged = false;

  /// A drag or resize by the user is under way.
  bool inMoveLoop = false;

  /// The monitors cannot be read (a partial or failed enumeration).
  bool unreadable = false;

  /// Every rect placed, in order, and whether the window was visible then.
  final placed = <Rect>[];
  final placedVisible = <bool>[];
  final frames = <FrameSpec>[];

  /// When set, geometry answers wait for it.
  Completer<void>? gate;

  /// When set, placements wait for it.
  Completer<void>? placeGate;

  /// Runs when a placement is asked for, before it is made.
  void Function(Rect target)? beforePlace;

  /// Thrown by the next placements, while set.
  Object? placeThrows;

  /// Windows refuses the placements, while set.
  bool placeFails = false;

  /// Windows refuses the placements this says no to.
  bool Function(Rect target)? refuse;
  int geometryCalls = 0;

  /// The user drags the window to [r] (its visible rect).
  void userMoves(Rect r) => visibleRect = r;

  /// The monitors and the window now, as the runner reads them.
  WindowGeometry snapshot() => WindowGeometry(
    monitors: unreadable ? const [] : monitors,
    window: WindowInfo(
      outer: visibleRect.inflate(4),
      visibleRect: visibleRect,
      visible: visible,
      minimized: minimized,
      maximized: maximized,
      arranged: arranged,
      inMoveLoop: inMoveLoop,
    ),
  );

  /// What the runner sends when the user's drag ends (or a Windows-key
  /// move is over): the window as the user left it.
  UserPlacement userPlacement({bool moved = true}) =>
      (moved: moved, geometry: snapshot());

  @override
  Future<WindowGeometry?> geometry() async {
    geometryCalls++;
    final g = gate;
    if (g != null) await g.future;
    return snapshot();
  }

  @override
  Future<void> show() async => visible = true;

  @override
  Future<PlaceResult> placeVisible(Rect r) async {
    final e = placeThrows;
    if (e != null) throw e;
    beforePlace?.call(r);
    final g = placeGate;
    if (g != null) await g.future;
    placed.add(r);
    placedVisible.add(visible);
    final on = monitors.where(
      (m) =>
          m.work.inflate(1).contains(r.topLeft) &&
          r.right <= m.work.right + 1 &&
          r.bottom <= m.work.bottom + 1,
    );
    if (placeFails || (refuse?.call(r) ?? false) || on.isEmpty) {
      return (ok: false, visible: visibleRect);
    }
    final mon = on.first;
    var min = Size.zero;
    final frame = frames.isEmpty ? null : frames.last;
    if (frame != null && !frame.widget) {
      min = Size(
        math.min(frame.minSize.width * mon.scale, mon.work.width),
        math.min(frame.minSize.height * mon.scale, mon.work.height),
      );
    }
    visibleRect = Rect.fromLTWH(
      r.left,
      r.top,
      math.max(r.width, min.width),
      math.max(r.height, min.height),
    );
    return (ok: visibleRect == r, visible: visibleRect);
  }

  @override
  Future<void> setFrame(FrameSpec spec, {bool force = false}) async =>
      frames.add(spec);
  @override
  Future<void> syncPlacement() async {}
}

/// Timers the test fires by hand.
class FakeClock {
  final pending = <(Duration, void Function())>[];

  Timer schedule(Duration after, void Function() run) {
    final entry = (after, run);
    pending.add(entry);
    return _FakeTimer(() => pending.remove(entry));
  }

  /// Runs the timers due now (each once).
  void fire() {
    final due = [...pending];
    pending.clear();
    for (final (_, run) in due) {
      run();
    }
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this._cancel);
  final void Function() _cancel;
  bool _active = true;

  @override
  void cancel() {
    if (_active) _cancel();
    _active = false;
  }

  @override
  bool get isActive => _active;
  @override
  int get tick => 0;
}

const widgetFrame = FrameSpec.widget(
  dark: false,
  resizable: true,
  aspect: widgetAspect,
  minSize: widgetMinSize,
  maxSize: widgetMaxSize,
);

/// A controller over [desk], its settings in memory.
({WindowController c, FakeWindow w, Settings Function() s, FakeClock clock})
makeController(
  FakeDesk desk, {
  Settings initial = const Settings(),
  FrameSpec Function(WindowMode, Settings)? frameFor,
}) {
  final w = FakeWindow(desk);
  final clock = FakeClock();
  var settings = initial;
  final c = WindowController(
    w,
    shell: desk,
    frameFor: (m) =>
        frameFor?.call(m, settings) ??
        (m == WindowMode.widget
            ? widgetFrame
            : const FrameSpec.dashboard(
                dark: false,
                minSize: dashboardMinSize,
              )),
    readSettings: () => settings,
    writeSettings: (s) async => settings = s,
    onVisibilityChanged: (_) {},
    schedule: clock.schedule,
  );
  return (c: c, w: w, s: () => settings, clock: clock);
}

/// Puts the controller into mode [m] and shows it, as the app does.
Future<void> shown(WindowController c, WindowMode m) async {
  await c.place(m);
  await c.show();
}

/// Lets every pending future of the controller finish.
Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// A saved place without its sequence number (the per-mode recency).
List<double>? place(List<double>? v) => v?.take(6).toList();
