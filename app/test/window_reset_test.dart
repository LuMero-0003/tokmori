import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/native_shell.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';

import 'window_fakes.dart';

/// Explicit resets (GPT review 2, finding 7).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the widget size reset from the tray while hidden is saved', () async {
    final desk = FakeDesk();
    final t = makeController(desk);
    addTearDown(t.c.dispose);
    await shown(t.c, WindowMode.widget);
    desk.userMoves(const Rect.fromLTWH(800, 600, 936, 336));
    t.c.onUserPlaced(desk.userPlacement());
    await settle();
    t.c.hide();
    await t.c.resetWidgetSize();
    expect(place(t.s().layoutBounds.values.single['widget']), [
      0,
      800,
      600,
      312,
      112,
      96,
    ]);
  });

  test('"창 위치 초기화" clears the places and a write still queued '
      'before it does not bring one back', () async {
    final desk = FakeDesk();
    var settings = const Settings(
      bounds: {
        'widget': [1, 2, 3, 4],
      },
    );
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
    addTearDown(c.dispose);
    final shownDone = shown(c, WindowMode.dashboard);
    await settle();
    await shownDone;
    // Two user moves: the first is being written, the second waits.
    desk.userMoves(const Rect.fromLTWH(300, 180, 886, 553));
    c.onUserPlaced(desk.userPlacement());
    desk.userMoves(const Rect.fromLTWH(400, 180, 886, 553));
    c.onUserPlaced(desk.userPlacement());
    await settle();
    final reset = c.forgetPlaces();
    hold.complete();
    hold = null;
    await reset;
    await c.flushBounds();
    expect(settings.layoutBounds, isEmpty);
    expect(settings.bounds, isEmpty);
  });

  test('"창 위치 초기화" puts the window at its default place now, and '
      'that placement is not saved', () async {
    final desk = FakeDesk();
    final t = makeController(desk);
    addTearDown(t.c.dispose);
    await shown(t.c, WindowMode.dashboard);
    desk.userMoves(const Rect.fromLTWH(300, 180, 886, 553));
    t.c.onUserPlaced(desk.userPlacement());
    await settle();
    await t.c.forgetPlaces();
    await settle();
    final def = targetVisible(
      WindowMode.dashboard,
      desk.monitors,
      layoutKeyOf(desk.monitors),
      const Settings(),
    );
    expect(desk.visibleRect, def);
    expect(t.s().layoutBounds, isEmpty);
  });
}
