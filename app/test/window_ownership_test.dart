import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';

import 'window_fakes.dart';

/// Placement results, recovery and who owns a move (GPT review 2,
/// findings 2, 3, 5, 6 and 13).
final _left = monitor(const Rect.fromLTWH(0, 0, 1920, 1080));
final _right = monitor(const Rect.fromLTWH(1920, 0, 2560, 1440));
const _onTwo = Rect.fromLTWH(2200, 100, 886, 553);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ({WindowController c, FakeDesk desk, Settings Function() s, FakeClock clock})
  make({Settings initial = const Settings()}) {
    final desk = FakeDesk(monitors: [_left, _right]);
    final t = makeController(desk, initial: initial);
    addTearDown(t.c.dispose);
    return (c: t.c, desk: desk, s: t.s, clock: t.clock);
  }

  Future<void> userPlaces(WindowController c, FakeDesk d, Rect r) async {
    d.userMoves(r);
    c.onUserPlaced(d.userPlacement());
    await settle();
  }

  Future<void> fire(FakeClock clock, [int times = 1]) async {
    for (var i = 0; i < times; i++) {
      clock.fire();
      await settle();
    }
  }

  group('a placement that fails', () {
    test('is tried again, and saving waits for it', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      await userPlaces(t.c, t.desk, _onTwo);
      t.desk.monitors = [_left];
      t.c.onDisplayChanged();
      await settle();
      t.desk.placeFails = true;
      t.desk.monitors = [_left, _right];
      t.c.onDisplayChanged();
      await settle();
      expect(t.desk.visibleRect, isNot(_onTwo));
      expect(t.clock.pending, isNotEmpty);
      t.desk.placeFails = false;
      await fire(t.clock);
      expect(t.desk.visibleRect, _onTwo);
    });

    test(
      'whose target monitor went away meanwhile is not taken as made',
      () async {
        final t = make();
        await shown(t.c, WindowMode.dashboard);
        await userPlaces(t.c, t.desk, _onTwo);
        t.desk.monitors = [_left];
        t.c.onDisplayChanged();
        await settle();
        final onOne = t.desk.visibleRect;
        // Back to two monitors, but the right one goes again before the
        // runner places the window there.
        t.desk.beforePlace = (_) => t.desk.monitors = [_left];
        t.desk.monitors = [_left, _right];
        t.c.onDisplayChanged();
        await settle();
        t.desk.beforePlace = null;
        expect(t.desk.visibleRect, onOne);
        expect(t.clock.pending, isNotEmpty, reason: 'tried again');
        await fire(t.clock);
        expect(_left.work.contains(t.desk.visibleRect.topLeft), isTrue);
        expect(t.clock.pending, isEmpty);
      },
    );

    test('an older placement finishing late does not count for a newer '
        'display change', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      await userPlaces(t.c, t.desk, _onTwo);
      const onOne = Rect.fromLTWH(40, 300, 886, 553);
      t.desk.monitors = [_left];
      t.c.onDisplayChanged();
      await settle();
      await userPlaces(t.c, t.desk, onOne);
      // To two monitors: its placement is held up in the runner.
      t.desk.placeGate = Completer<void>();
      t.desk.monitors = [_left, _right];
      t.c.onDisplayChanged();
      await settle();
      // Back to one before it finishes.
      t.desk.monitors = [_left];
      t.c.onDisplayChanged();
      await settle();
      t.desk.placeGate!.complete();
      t.desk.placeGate = null;
      await settle();
      expect(t.desk.visibleRect, onOne);
    });

    test('again and again: the window is kept inside the nearest work area '
        'and the retries stop', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      await userPlaces(t.c, t.desk, _onTwo);
      // Windows keeps refusing the saved place.
      t.desk.refuse = (r) => r == _onTwo;
      t.desk.visibleRect = const Rect.fromLTWH(1800, 100, 886, 553);
      t.c.onDisplayChanged();
      await settle();
      await fire(t.clock, WindowController.maxRetries + 3);
      expect(t.clock.pending, isEmpty);
      final v = t.desk.visibleRect;
      // It was mostly on the right monitor: fully inside its work area.
      expect(v, const Rect.fromLTWH(1920, 100, 886, 553));
    });
  });

  group('the first placement', () {
    test('made once the monitors can be read is the saved or default '
        'place, not where the hidden window happens to be', () async {
      final t = make();
      t.desk.unreadable = true;
      t.desk.visibleRect = const Rect.fromLTWH(5, 5, 300, 300);
      await t.c.place(WindowMode.widget);
      expect(t.desk.placed, isEmpty);
      t.desk.unreadable = false;
      await t.c.show();
      final def = targetVisible(
        WindowMode.widget,
        [_left, _right],
        layoutKeyOf([_left, _right]),
        const Settings(),
      );
      expect(t.desk.visibleRect, def);
      expect(t.desk.visible, isTrue);
    });

    test('a retry while hidden and a failed read at show still end in a '
        'placement', () async {
      final t = make();
      await shown(t.c, WindowMode.widget);
      const chosen = Rect.fromLTWH(3000, 800, 468, 168);
      await userPlaces(t.c, t.desk, chosen);
      t.c.hide();
      t.desk.monitors = [_left];
      t.desk.visibleRect = const Rect.fromLTWH(1000, 500, 468, 168);
      t.desk.unreadable = true;
      t.c.onDisplayChanged();
      await settle();
      t.desk.unreadable = false;
      t.desk.monitors = [_left, _right];
      await fire(t.clock);
      // Hidden: waits for show; then the read fails.
      t.desk.unreadable = true;
      await t.c.show();
      expect(t.desk.visible, isTrue);
      expect(t.clock.pending, isNotEmpty, reason: 'recovery rearmed');
      t.desk.unreadable = false;
      await fire(t.clock);
      expect(t.desk.visibleRect, chosen);
    });
  });

  group('the user\'s drag', () {
    test('is never interrupted by a placement; one held during it is made '
        'when it ends where it began', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      await userPlaces(t.c, t.desk, _onTwo);
      t.desk.monitors = [_left];
      t.c.onDisplayChanged();
      await settle();
      t.desk.inMoveLoop = true;
      final placed = t.desk.placed.length;
      t.desk.monitors = [_left, _right];
      t.c.onDisplayChanged();
      await settle();
      expect(t.desk.placed.length, placed);
      t.desk.inMoveLoop = false;
      t.c.onUserPlaced(t.desk.userPlacement(moved: false));
      await settle();
      expect(t.desk.visibleRect, _onTwo);
    });

    test('that moved it is the user\'s place, not moved back', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      await userPlaces(t.c, t.desk, _onTwo);
      t.desk.inMoveLoop = true;
      t.desk.monitors = [_left];
      t.c.onDisplayChanged();
      await settle();
      t.desk.inMoveLoop = false;
      final placed = t.desk.placed.length;
      await userPlaces(t.c, t.desk, const Rect.fromLTWH(500, 400, 886, 553));
      expect(t.desk.placed.length, placed);
      expect(place(t.s().layoutBounds[layoutKeyOf([_left])]!['dashboard']), [
        0,
        500,
        400,
        886,
        553,
        96,
      ]);
    });
  });

  group('a window Windows arranged', () {
    test('back to normal: placed once, however many notices come', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      await userPlaces(t.c, t.desk, _onTwo);
      t.desk.maximized = true;
      t.desk.monitors = [_left];
      t.c.onDisplayChanged();
      await settle();
      t.desk.monitors = [_left, _right];
      t.c.onDisplayChanged();
      await settle();
      t.desk.maximized = false;
      t.desk.visibleRect = const Rect.fromLTWH(30, 30, 886, 553);
      t.desk.gate = Completer<void>();
      final placed = t.desk.placed.length;
      t.c.onWindowNormal();
      t.c.onWindowNormal();
      t.c.onMaximizedChanged(false);
      await settle();
      t.desk.gate!.complete();
      t.desk.gate = null;
      await settle();
      expect(t.desk.placed.length, placed + 1);
      expect(t.desk.visibleRect, _onTwo);
    });

    test('a switch to the widget from a maximized or snapped dashboard '
        'places the widget', () async {
      for (final arrange in [
        (FakeDesk d) => d.maximized = true,
        (FakeDesk d) => d.arranged = true,
      ]) {
        final t = make();
        await shown(t.c, WindowMode.dashboard);
        arrange(t.desk);
        final placed = t.desk.placed.length;
        await t.c.place(WindowMode.widget);
        expect(t.desk.placed.length, placed + 1);
      }
    });

    test('a hidden snapped dashboard is not placed when shown; it is once '
        'unsnapped', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      await userPlaces(t.c, t.desk, _onTwo);
      t.c.hide();
      t.desk.arranged = true;
      t.desk.monitors = [_left];
      t.c.onDisplayChanged();
      await settle();
      t.desk.monitors = [_left, _right];
      t.c.onDisplayChanged();
      await settle();
      final placed = t.desk.placed.length;
      await t.c.show();
      expect(t.desk.placed.length, placed);
      t.desk.arranged = false;
      t.desk.visibleRect = const Rect.fromLTWH(30, 30, 886, 553);
      t.c.onWindowNormal();
      await settle();
      expect(t.desk.visibleRect, _onTwo);
    });
  });

  test(
    'closed while a placement is under way: nothing touched after',
    () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      t.desk.placeGate = Completer<void>();
      t.desk.monitors = [_left];
      t.desk.visibleRect = const Rect.fromLTWH(3000, 100, 886, 553);
      t.c.onDisplayChanged();
      await settle();
      t.c.dispose();
      t.desk.placeGate!.complete();
      await settle();
      t.c.onMaximizedChanged(true);
      t.c.onWindowNormal();
      t.c.onUserPlaced(t.desk.userPlacement());
      await settle();
      expect(t.clock.pending, isEmpty);
    },
  );
}
