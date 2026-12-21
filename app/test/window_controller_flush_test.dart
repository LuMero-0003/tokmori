import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/settings.dart';

import 'window_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // No real time: what the runner reports and when it answers decide.
  test('a dashboard save waiting on the runner across a switch to the '
      'widget keeps the dashboard rect, not the widget\'s', () async {
    final desk = FakeDesk();
    final t = makeController(desk);
    addTearDown(t.c.dispose);

    await shown(t.c, WindowMode.dashboard);
    desk.userMoves(const Rect.fromLTWH(300, 180, 886, 553));
    // The runner answers only when told to.
    desk.gate = Completer<void>();
    t.c.onUserPlaced(loop: true);
    final switching = t.c.place(WindowMode.widget);
    await settle();
    expect(t.c.mode, WindowMode.dashboard, reason: 'waits for the save');
    desk.gate!.complete();
    desk.gate = null;
    await switching;

    expect(t.c.mode, WindowMode.widget);
    expect(t.s().layoutBounds.values.single['dashboard'], [
      0,
      300,
      180,
      886,
      553,
      96,
    ]);
  });

  test('closed while the runner answers: nothing is written', () async {
    final desk = FakeDesk();
    final t = makeController(desk);
    await shown(t.c, WindowMode.dashboard);
    final before = t.s();
    desk.gate = Completer<void>();
    desk.userMoves(const Rect.fromLTWH(300, 180, 886, 553));
    t.c.onUserPlaced(loop: true);
    await settle();
    t.c.dispose();
    desk.gate!.complete();
    await settle();
    expect(identical(t.s(), before), isTrue);
  });
}
