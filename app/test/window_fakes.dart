import 'dart:async';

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
/// rect and state. Placing honours a minimum size as Windows does
/// ([minVisible], none by default), and [gate] can hold the geometry
/// answers (a slow runner).
class FakeDesk extends NativeShell {
  FakeDesk({List<MonitorInfo>? monitors})
    : monitors = monitors ?? [monitor(const Rect.fromLTWH(0, 0, 1920, 1080))];

  List<MonitorInfo> monitors;
  Rect visibleRect = const Rect.fromLTWH(200, 120, 886, 553);
  bool visible = true;
  bool minimized = false;
  bool maximized = false;
  bool arranged = false;
  Size minVisible = Size.zero;

  /// Every rect placed, in order, and whether the window was visible then.
  final placed = <Rect>[];
  final placedVisible = <bool>[];
  final frames = <FrameSpec>[];

  /// When set, geometry answers wait for it.
  Completer<void>? gate;
  int geometryCalls = 0;

  /// The user drags the window to [r] (its visible rect).
  void userMoves(Rect r) => visibleRect = r;

  @override
  Future<WindowGeometry?> geometry() async {
    geometryCalls++;
    final g = gate;
    if (g != null) await g.future;
    return WindowGeometry(
      monitors: monitors,
      window: WindowInfo(
        outer: visibleRect.inflate(4),
        visibleRect: visibleRect,
        visible: visible,
        minimized: minimized,
        maximized: maximized,
        arranged: arranged,
      ),
    );
  }

  /// Thrown by the next placements, while set.
  Object? placeThrows;

  @override
  Future<void> show() async => visible = true;

  @override
  Future<Rect?> placeVisible(Rect r) async {
    final e = placeThrows;
    if (e != null) throw e;
    placed.add(r);
    placedVisible.add(visible);
    visibleRect = Rect.fromLTWH(
      r.left,
      r.top,
      r.width < minVisible.width ? minVisible.width : r.width,
      r.height < minVisible.height ? minVisible.height : r.height,
    );
    return visibleRect;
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
            : const FrameSpec.dashboard(dark: false)),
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
