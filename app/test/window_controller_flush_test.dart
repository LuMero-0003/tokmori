import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/native_shell.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';

import 'window_fakes.dart';

/// A controller whose settings writes wait for [hold] while it is set.
({WindowController c, Settings Function() s, void Function() release})
_slowWrites(FakeDesk desk) {
  var settings = const Settings();
  Completer<void>? hold = Completer<void>();
  final c = WindowController(
    FakeWindow(desk),
    shell: desk,
    frameFor: (m) => m == WindowMode.widget
        ? widgetFrame
        : const FrameSpec.dashboard(dark: false),
    readSettings: () => settings,
    writeSettings: (s) async {
      final h = hold;
      if (h != null) await h.future;
      settings = s;
    },
    onVisibilityChanged: (_) {},
    schedule: FakeClock().schedule,
  );
  return (
    c: c,
    s: () => settings,
    release: () {
      hold?.complete();
      hold = null;
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // No real time: what the runner reports and when writes finish decide.
  test('a dashboard place still being written when the user switches to '
      'the widget is the dashboard\'s, and the switch waits for it', () async {
    final desk = FakeDesk();
    final t = _slowWrites(desk);
    addTearDown(t.c.dispose);
    await shown(t.c, WindowMode.dashboard);
    desk.userMoves(const Rect.fromLTWH(300, 180, 886, 553));
    t.c.onUserPlaced(desk.userPlacement());
    final switching = t.c.place(WindowMode.widget);
    await settle();
    expect(t.c.mode, WindowMode.dashboard, reason: 'waits for the write');
    t.release();
    await switching;
    expect(t.c.mode, WindowMode.widget);
    expect(place(t.s().layoutBounds.values.single['dashboard']), [
      0,
      300,
      180,
      886,
      553,
      96,
    ]);
  });

  test('what is saved is where the user left the window, whatever moves '
      'it before the write', () async {
    final desk = FakeDesk();
    final t = _slowWrites(desk);
    addTearDown(t.c.dispose);
    await shown(t.c, WindowMode.dashboard);
    desk.userMoves(const Rect.fromLTWH(300, 180, 886, 553));
    final left = desk.userPlacement();
    t.c.onUserPlaced(left);
    // Windows moves it and the displays change before the write.
    desk.visibleRect = const Rect.fromLTWH(10, 10, 886, 553);
    t.c.onDisplayChanged();
    await settle();
    t.release();
    await t.c.flushBounds();
    expect(place(t.s().layoutBounds[left.geometry!.layoutKey]!['dashboard']), [
      0,
      300,
      180,
      886,
      553,
      96,
    ]);
  });

  test('closed while a place is being written: nothing more is written '
      'after it', () async {
    final desk = FakeDesk();
    final t = _slowWrites(desk);
    t.release();
    await shown(t.c, WindowMode.dashboard);
    final before = t.s();
    t.c.dispose();
    desk.userMoves(const Rect.fromLTWH(300, 180, 886, 553));
    t.c.onUserPlaced(desk.userPlacement());
    await settle();
    expect(identical(t.s(), before), isTrue);
  });
}
