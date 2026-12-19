import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:tokmori/desktop/native_shell.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';
import 'package:window_manager/window_manager.dart';

/// Just enough of a window: bounds, visibility, one listener.
class FakeWindow implements Window {
  Rect rect = const Rect.fromLTWH(200, 120, 900, 560);
  bool visible = true;
  FutureOr<void> Function(WindowEvent)? listener;

  @override
  na.Rectangle get bounds => rect.toNative();
  @override
  set bounds(na.Rectangle value) => rect = value.toRect();
  @override
  bool get isVisible => visible;
  @override
  void hide() => visible = false;
  @override
  bool get isMaximized => false;
  @override
  bool get isMinimized => false;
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

/// Answers "is the dashboard snapped?" only when told to.
class SlowShell extends NativeShell {
  final asked = <Completer<bool>>[];

  @override
  Future<bool> windowArranged() {
    final c = Completer<bool>();
    asked.add(c);
    return c.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a dashboard save waiting on the runner across a switch to the '
      'widget keeps the dashboard rect, not the widget\'s', () async {
    final window = FakeWindow();
    final shell = SlowShell();
    var settings = const Settings();
    final c = WindowController(
      window,
      shell: shell,
      frameFor: (_) => const FrameSpec.dashboard(dark: false),
      readSettings: () => settings,
      writeSettings: (s) async => settings = s,
      onVisibilityChanged: (_) {},
      workAreas: () => const [Rect.fromLTWH(0, 0, 2560, 1400)],
      primaryWorkArea: () => const Rect.fromLTWH(0, 0, 2560, 1400),
    );
    addTearDown(c.dispose);

    await c.place(WindowMode.dashboard);
    // Past the switch's settle time, then the user moves the dashboard.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    window.rect = const Rect.fromLTWH(300, 180, 900, 560);
    await window.listener!(
      const WindowMovedEvent(
        windowId: 1,
        newPosition: na.Point(x: 300, y: 180),
      ),
    );
    // The save timer fires and asks the runner whether it is snapped.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(shell.asked, hasLength(1));

    // Meanwhile: to the widget. The runner answers only after that.
    final switching = c.place(WindowMode.widget);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    shell.asked.single.complete(false);
    await switching;

    expect(c.mode, WindowMode.widget);
    expect(settings.bounds['dashboard'], [300.0, 180.0, 900.0, 560.0]);
  });

  test('closed while the runner answers: nothing is written', () async {
    final window = FakeWindow();
    final shell = SlowShell();
    var settings = const Settings();
    var writes = 0;
    final c = WindowController(
      window,
      shell: shell,
      frameFor: (_) => const FrameSpec.dashboard(dark: false),
      readSettings: () => settings,
      writeSettings: (s) async {
        writes++;
        settings = s;
      },
      onVisibilityChanged: (_) {},
      workAreas: () => const [Rect.fromLTWH(0, 0, 2560, 1400)],
      primaryWorkArea: () => const Rect.fromLTWH(0, 0, 2560, 1400),
    );
    await c.place(WindowMode.dashboard);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await window.listener!(
      const WindowMovedEvent(
        windowId: 1,
        newPosition: na.Point(x: 300, y: 180),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final before = writes;
    c.dispose();
    shell.asked.single.complete(false);
    await Future<void>.delayed(Duration.zero);
    expect(writes, before);
  });
}
