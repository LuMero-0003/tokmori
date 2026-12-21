import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/native_shell.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';

import 'window_fakes.dart';

/// Two monitors side by side (physical px), then variations of them.
final _left = monitor(const Rect.fromLTWH(0, 0, 1920, 1080));
final _right = monitor(const Rect.fromLTWH(1920, 0, 2560, 1440));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ({WindowController c, FakeDesk desk, Settings Function() s, FakeClock clock})
  make({Settings initial = const Settings(), List<MonitorInfo>? monitors}) {
    final desk = FakeDesk(monitors: monitors ?? [_left, _right]);
    final t = makeController(desk, initial: initial);
    addTearDown(t.c.dispose);
    return (c: t.c, desk: desk, s: t.s, clock: t.clock);
  }

  Future<void> userPlaces(WindowController c, FakeDesk desk, Rect r) async {
    desk.userMoves(r);
    c.onUserPlaced(desk.userPlacement());
    await settle();
  }

  Future<void> displaysChange(
    WindowController c,
    FakeDesk desk,
    List<MonitorInfo> to, {
    Rect? windowsMovesItTo,
  }) async {
    desk.monitors = to;
    if (windowsMovesItTo != null) desk.visibleRect = windowsMovesItTo;
    c.onDisplayChanged();
    await settle();
  }

  test('a move Windows makes when a monitor goes away does not replace the '
      'place the user chose on that layout', () async {
    final t = make();
    await shown(t.c, WindowMode.widget);
    const chosen = Rect.fromLTWH(3000, 800, 468, 168);
    await userPlaces(t.c, t.desk, chosen);
    final two = layoutKeyOf([_left, _right]);
    // The right monitor turns off: Windows moves the widget onto the left.
    await displaysChange(t.c, t.desk, [
      _left,
    ], windowsMovesItTo: const Rect.fromLTWH(1000, 500, 468, 168));
    expect(t.desk.visibleRect, const Rect.fromLTWH(1000, 500, 468, 168));
    // Windows moves it once more after the change: no userPlaced from the
    // runner for that, so nothing to save.
    t.desk.visibleRect = const Rect.fromLTWH(1010, 510, 468, 168);
    await settle();
    // The monitor comes back: the widget returns to where the user put it.
    await displaysChange(t.c, t.desk, [_left, _right]);
    expect(t.desk.visibleRect, chosen);
    expect(t.s().layoutBounds.keys, [two]);
    expect(place(t.s().layoutBounds[two]!['widget']), [
      1,
      1080,
      800,
      468,
      168,
      96,
    ]);
  });

  test('a place the user chooses on each layout comes back with it', () async {
    final t = make();
    await shown(t.c, WindowMode.dashboard);
    const onTwo = Rect.fromLTWH(2200, 100, 886, 553);
    await userPlaces(t.c, t.desk, onTwo);
    await displaysChange(t.c, t.desk, [
      _left,
    ], windowsMovesItTo: const Rect.fromLTWH(600, 100, 886, 553));
    // On one monitor the user moves it again: saved for that layout.
    const onOne = Rect.fromLTWH(40, 300, 886, 553);
    await userPlaces(t.c, t.desk, onOne);
    expect(place(t.s().layoutBounds[layoutKeyOf([_left])]!['dashboard']), [
      0,
      40,
      300,
      886,
      553,
      96,
    ]);
    await displaysChange(t.c, t.desk, [_left, _right]);
    expect(t.desk.visibleRect, onTwo);
    await displaysChange(t.c, t.desk, [_left]);
    expect(t.desk.visibleRect, onOne);
  });

  test('another scale, resolution or arrangement of the same monitors is '
      'another layout, with its own place', () async {
    final t = make();
    await shown(t.c, WindowMode.widget);
    await userPlaces(t.c, t.desk, const Rect.fromLTWH(100, 100, 468, 168));
    final keys = {
      layoutKeyOf([_left, _right]),
      // The left one at 150 %.
      layoutKeyOf([
        monitor(const Rect.fromLTWH(0, 0, 1920, 1080), dpi: 144),
        _right,
      ]),
      // The right one at another resolution.
      layoutKeyOf([_left, monitor(const Rect.fromLTWH(1920, 0, 1920, 1080))]),
      // The right one above the left one.
      layoutKeyOf([_left, monitor(const Rect.fromLTWH(0, -1440, 2560, 1440))]),
    };
    expect(keys, hasLength(4));
    // The same monitors listed in another order: the same layout.
    expect(layoutKeyOf([_right, _left]), layoutKeyOf([_left, _right]));
    // Nothing in a key names a monitor or the PC: numbers only.
    for (final k in keys) {
      expect(k, matches(RegExp(r'^[-0-9,x@dpi;]+$')));
    }

    // A scale change alone: the place the user chose at 100 % comes back
    // when 100 % does.
    final scaled = [
      monitor(const Rect.fromLTWH(0, 0, 1920, 1080), dpi: 144),
      _right,
    ];
    await displaysChange(t.c, t.desk, scaled);
    await userPlaces(t.c, t.desk, const Rect.fromLTWH(900, 600, 702, 252));
    await displaysChange(t.c, t.desk, [_left, _right]);
    expect(t.desk.visibleRect, const Rect.fromLTWH(100, 100, 468, 168));
    await displaysChange(t.c, t.desk, scaled);
    expect(t.desk.visibleRect, const Rect.fromLTWH(900, 600, 702, 252));
  });

  group('monitors that cannot be read', () {
    test('keep the last layout, save nothing and are asked again a few '
        'times', () async {
      final t = make();
      await shown(t.c, WindowMode.widget);
      await userPlaces(t.c, t.desk, const Rect.fromLTWH(3000, 800, 468, 168));
      final saved = t.s();
      final empty = MonitorInfo(
        frame: const Rect.fromLTWH(1920, 0, 2560, 1440),
        work: const Rect.fromLTWH(1920, 0, 0, 0),
        dpi: 96,
      );
      for (final unusable in [
        <MonitorInfo>[],
        [_left, empty],
      ]) {
        await displaysChange(t.c, t.desk, unusable);
        final placed = t.desk.placed.length;
        // A move meanwhile is not saved either.
        await userPlaces(t.c, t.desk, const Rect.fromLTWH(10, 10, 468, 168));
        expect(identical(t.s(), saved), isTrue);
        // The placement, then only keeping it inside: both bounded.
        for (var i = 0; i < 2 * WindowController.maxRetries + 2; i++) {
          t.clock.fire();
          await settle();
        }
        expect(t.clock.pending, isEmpty, reason: 'retries are bounded');
        expect(t.desk.placed.length, placed);
      }
      // Readable again: placed for them.
      await displaysChange(t.c, t.desk, [_left, _right]);
      expect(t.desk.visibleRect, const Rect.fromLTWH(3000, 800, 468, 168));
    });

    test('a retry places the window once they can be read', () async {
      final t = make();
      await shown(t.c, WindowMode.widget);
      await userPlaces(t.c, t.desk, const Rect.fromLTWH(3000, 800, 468, 168));
      await displaysChange(t.c, t.desk, []);
      t.desk.monitors = [_left, _right];
      t.desk.visibleRect = const Rect.fromLTWH(10, 10, 468, 168);
      t.clock.fire();
      await settle();
      expect(t.desk.visibleRect, const Rect.fromLTWH(3000, 800, 468, 168));
    });
  });

  test('a mode switch while the displays are being placed for does not '
      'leave saving off', () async {
    final t = make();
    await shown(t.c, WindowMode.dashboard);
    // The runner is slow to answer the display change's geometry.
    t.desk.gate = Completer<void>();
    t.desk.monitors = [_left];
    t.c.onDisplayChanged();
    await settle();
    final switching = t.c.place(WindowMode.widget);
    await settle();
    t.desk.gate!.complete();
    t.desk.gate = null;
    await switching;
    await t.c.show();
    await settle();
    await userPlaces(t.c, t.desk, const Rect.fromLTWH(500, 500, 468, 168));
    expect(place(t.s().layoutBounds[layoutKeyOf([_left])]?['widget']), [
      0,
      500,
      500,
      468,
      168,
      96,
    ]);
  });

  test('a drag across monitors of different scales is the user\'s place, '
      'with the scale of the monitor it ends on', () async {
    final hi = monitor(const Rect.fromLTWH(0, 0, 3840, 2160), dpi: 144);
    final t = make(monitors: [hi, _right.copyAt(3840)]);
    await shown(t.c, WindowMode.dashboard);
    await userPlaces(t.c, t.desk, const Rect.fromLTWH(4000, 100, 886, 553));
    expect(place(t.s().layoutBounds.values.single['dashboard']), [
      1,
      160,
      100,
      886,
      553,
      96,
    ]);
    expect(t.desk.placed, hasLength(1), reason: 'only the mode switch');
  });

  group('a dashboard Windows arranges', () {
    for (final (name, set) in [
      ('maximized', (FakeDesk d, bool v) => d.maximized = v),
      ('snapped', (FakeDesk d, bool v) => d.arranged = v),
      ('minimized', (FakeDesk d, bool v) => d.minimized = v),
    ]) {
      test('$name: held for a display change until it is normal again, '
          'and that placement is not saved', () async {
        final t = make();
        await shown(t.c, WindowMode.dashboard);
        const onTwo = Rect.fromLTWH(2200, 100, 886, 553);
        await userPlaces(t.c, t.desk, onTwo);
        set(t.desk, true);
        final placed = t.desk.placed.length;
        await displaysChange(t.c, t.desk, [_left]);
        await displaysChange(t.c, t.desk, [_left, _right]);
        expect(t.desk.placed.length, placed, reason: 'Windows\' to arrange');
        // Saved nothing while arranged, even when told so.
        final saved = t.s();
        await userPlaces(t.c, t.desk, const Rect.fromLTWH(0, 0, 1920, 1040));
        expect(identical(t.s(), saved), isTrue);
        // Back to normal, where Windows left it: placed for the layout.
        set(t.desk, false);
        t.desk.visibleRect = const Rect.fromLTWH(30, 30, 886, 553);
        t.c.onWindowNormal();
        await settle();
        expect(t.desk.visibleRect, onTwo);
        expect(identical(t.s(), saved), isTrue);
      });
    }

    test('a keyboard move of a held window, once it is normal, is the '
        'user\'s place on the new layout', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      const onTwo = Rect.fromLTWH(2200, 100, 886, 553);
      await userPlaces(t.c, t.desk, onTwo);
      t.desk.maximized = true;
      await displaysChange(t.c, t.desk, [_left]);
      await displaysChange(t.c, t.desk, [_left, _right]);
      t.desk.maximized = false;
      final placed = t.desk.placed.length;
      await userPlaces(t.c, t.desk, const Rect.fromLTWH(30, 30, 886, 553));
      expect(t.desk.visibleRect, const Rect.fromLTWH(30, 30, 886, 553));
      expect(t.desk.placed.length, placed, reason: 'not moved back');
      expect(
        place(t.s().layoutBounds[layoutKeyOf([_left, _right])]!['dashboard']),
        [0, 30, 30, 886, 553, 96],
      );
    });
  });

  test('a hidden window is placed for a display change when it is shown, '
      'before it is shown', () async {
    final t = make();
    await t.c.place(WindowMode.widget);
    await t.c.show();
    const chosen = Rect.fromLTWH(3000, 800, 468, 168);
    await userPlaces(t.c, t.desk, chosen);
    t.c.hide();
    await displaysChange(t.c, t.desk, [
      _left,
    ], windowsMovesItTo: const Rect.fromLTWH(5000, 300, 468, 168));
    final placed = t.desk.placed.length;
    expect(t.desk.visible, isFalse);
    await t.c.show();
    final shownAt = t.desk.visibleRect;
    expect(t.desk.placed.length, placed + 1);
    expect(t.desk.placedVisible.last, isFalse, reason: 'placed, then shown');
    expect(_left.work.contains(shownAt.topLeft), isTrue);
    expect(shownAt.right <= _left.work.right, isTrue);
    // And back where the user put it with both monitors.
    await displaysChange(t.c, t.desk, [_left, _right]);
    expect(t.desk.visibleRect, chosen);
  });

  group('a window snapped to an edge stays on it', () {
    // The visible edge on the work area's: the taskbar's top, the right
    // side of the screen.
    final work = _left.work;
    final snapped = Rect.fromLTWH(
      work.right - 468,
      work.bottom - 168,
      468,
      168,
    );

    test(
      'after hide and show, a mode switch and back, and a restart',
      () async {
        final t = make();
        await shown(t.c, WindowMode.widget);
        await userPlaces(t.c, t.desk, snapped);
        t.c.hide();
        await t.c.show();
        expect(t.desk.visibleRect, snapped);
        await shown(t.c, WindowMode.dashboard);
        await shown(t.c, WindowMode.widget);
        expect(t.desk.placed.last, snapped);
        // Started again with what was saved.
        final again = makeController(
          FakeDesk(monitors: [_left, _right]),
          initial: t.s(),
        );
        addTearDown(again.c.dispose);
        await again.c.place(WindowMode.widget);
        expect(again.c.mode, WindowMode.widget);
        expect(again.w.desk.placed.single, snapped);
      },
    );

    test('when its layout comes back', () async {
      final t = make();
      await shown(t.c, WindowMode.widget);
      await userPlaces(t.c, t.desk, snapped);
      await displaysChange(t.c, t.desk, [
        monitor(const Rect.fromLTWH(0, 0, 1920, 1080), dpi: 144),
        _right,
      ]);
      await displaysChange(t.c, t.desk, [_left, _right]);
      expect(t.desk.visibleRect, snapped);
    });
  });

  group('after the displays change', () {
    test('a dashboard larger than the new resolution is shrunk into it, '
        'below its minimum if it must', () async {
      final t = make();
      await shown(t.c, WindowMode.dashboard);
      await userPlaces(t.c, t.desk, const Rect.fromLTWH(300, 200, 1400, 820));
      final small = monitor(const Rect.fromLTWH(0, 0, 1280, 720));
      await displaysChange(t.c, t.desk, [small]);
      expect(t.desk.visibleRect, small.work);
      final tiny = monitor(const Rect.fromLTWH(0, 0, 600, 400));
      await displaysChange(t.c, t.desk, [tiny]);
      expect(t.desk.visibleRect, tiny.work);
      // Its size kept for its layout: back to it when the layout returns.
      await displaysChange(t.c, t.desk, [_left, _right]);
      expect(t.desk.visibleRect, const Rect.fromLTWH(300, 200, 1400, 820));
    });

    test('a widget hanging off a work area that changed is brought fully '
        'inside, on the monitor it is on', () async {
      final t = make();
      await shown(t.c, WindowMode.widget);
      await userPlaces(t.c, t.desk, const Rect.fromLTWH(4000, 1220, 468, 168));
      // The right monitor's taskbar grows (same layout).
      final taller = monitor(_right.frame, taskbar: 140);
      await displaysChange(t.c, t.desk, [_left, taller]);
      expect(t.desk.visibleRect, const Rect.fromLTWH(4000, 1132, 468, 168));
    });

    test('a widget on a layout it was never placed on keeps the size the '
        'user chose, at the place Windows gave it', () async {
      final t = make();
      await shown(t.c, WindowMode.widget);
      await userPlaces(t.c, t.desk, const Rect.fromLTWH(3000, 800, 468, 168));
      final scaled = monitor(const Rect.fromLTWH(0, 0, 1920, 1080), dpi: 120);
      await displaysChange(t.c, t.desk, [
        scaled,
      ], windowsMovesItTo: const Rect.fromLTWH(1700, 900, 470, 170));
      // 468 px at 100 % is 585 px at 125 %, in the widget's proportions.
      final r = t.desk.visibleRect;
      expect(r.width, 585);
      expect(
        r.right <= scaled.work.right && r.bottom <= scaled.work.bottom,
        isTrue,
      );
    });
  });

  test(
    'bounds saved before 0.3.6 (one window rect per mode) are where the '
    'first placement starts, and are dropped once a place is saved',
    () async {
      final t = make(
        initial: const Settings(
          bounds: {
            'widget': [500, 400, 400, 150],
          },
        ),
      );
      await shown(t.c, WindowMode.widget);
      // The card inside that window rect: 400 px wide, inset 5 px.
      expect(t.desk.visibleRect, const Rect.fromLTWH(505, 405, 390, 140));
      await userPlaces(t.c, t.desk, const Rect.fromLTWH(600, 400, 390, 140));
      expect(t.s().bounds, isEmpty);
      expect(t.s().layoutBounds.values.single['widget'], isNotNull);
    },
  );

  test('a widget saved on this layout comes back at both of its saved '
      'sides, an odd size and on the bottom edge included', () async {
    final key = layoutKeyOf([_left, _right]);
    // 238 x 86: from a 244 x 92 window with 3 px insets; its height
    // worked out from the width alone would be 85.
    final t = make(
      initial: Settings(
        layoutBounds: {
          key: {
            'widget': [0, 1600, 954, 238, 86, 96],
          },
        },
      ),
    );
    await shown(t.c, WindowMode.widget);
    expect(t.desk.visibleRect, const Rect.fromLTWH(1600, 954, 238, 86));
    expect(t.desk.visibleRect.bottom, _left.work.bottom);
  });

  test('the size last chosen on another layout is that mode\'s own most '
      'recent one, not the one of the layout used last by the other '
      'mode', () async {
    final t = make(monitors: [_left]);
    await shown(t.c, WindowMode.widget);
    // Layout A: widget size A.
    await userPlaces(t.c, t.desk, const Rect.fromLTWH(800, 600, 468, 168));
    // Layout B: widget size B.
    await displaysChange(t.c, t.desk, [_left, _right]);
    await userPlaces(t.c, t.desk, const Rect.fromLTWH(2000, 600, 624, 224));
    // Back on A, only the dashboard is moved.
    await displaysChange(t.c, t.desk, [_left]);
    await t.c.place(WindowMode.dashboard);
    await t.c.show();
    await userPlaces(t.c, t.desk, const Rect.fromLTWH(100, 100, 886, 553));
    // An unseen layout: the widget at size B.
    await t.c.place(WindowMode.widget);
    await t.c.show();
    await displaysChange(t.c, t.desk, [
      monitor(const Rect.fromLTWH(0, 0, 2560, 1440)),
    ]);
    expect(t.desk.visibleRect.size, const Size(624, 224));
  });

  test('the size reset is saved at once', () async {
    final t = make();
    await shown(t.c, WindowMode.widget);
    await userPlaces(t.c, t.desk, const Rect.fromLTWH(800, 600, 936, 336));
    await t.c.resetWidgetSize();
    expect(t.desk.visibleRect, const Rect.fromLTWH(800, 600, 312, 112));
    expect(place(t.s().layoutBounds.values.single['widget']), [
      0,
      800,
      600,
      312,
      112,
      96,
    ]);
  });

  test('turning edge snapping off reaches the runner', () async {
    final desk = FakeDesk();
    var snap = true;
    final t = makeController(
      desk,
      frameFor: (m, _) => m == WindowMode.widget
          ? FrameSpec.widget(
              dark: false,
              resizable: true,
              aspect: widgetAspect,
              minSize: widgetMinSize,
              maxSize: widgetMaxSize,
              snapEdges: snap,
            )
          : FrameSpec.dashboard(dark: false, snapEdges: snap),
    );
    addTearDown(t.c.dispose);
    await shown(t.c, WindowMode.widget);
    expect(desk.frames.last.snapEdges, isTrue);
    snap = false;
    await t.c.refreshFrame();
    expect(desk.frames.last.snapEdges, isFalse);
    // Unchanged: not sent again.
    final sent = desk.frames.length;
    await t.c.refreshFrame();
    expect(desk.frames.length, sent);
  });

  test(
    'at most $maxRememberedLayouts layouts are kept, the oldest dropped',
    () {
      var layouts = <String, Map<String, List<double>>>{};
      for (var i = 0; i < maxRememberedLayouts + 3; i++) {
        layouts = rememberLayoutBounds(layouts, 'L$i', 'widget', [
          0,
          i * 1.0,
          0,
          312,
          112,
          96,
        ]);
      }
      expect(layouts.length, maxRememberedLayouts);
      expect(layouts.keys.first, 'L3');
      // Using an old one again makes it the most recent.
      layouts = rememberLayoutBounds(layouts, 'L3', 'dashboard', [
        0,
        0,
        0,
        886,
        553,
        96,
      ]);
      expect(layouts.keys.last, 'L3');
      expect(layouts['L3']!.keys, containsAll(['widget', 'dashboard']));
    },
  );

  test('saved layouts read back; damaged entries, layouts of the earlier '
      'format and extra layouts are dropped', () {
    final s = const Settings().copyWith(
      layoutBounds: {
        'a': {
          'widget': [0, 1, 2, 312, 112, 96],
        },
        'b': {
          'dashboard': [1, 3, 4, 886, 553, 144],
        },
      },
    );
    expect(Settings.fromJson(s.toJson()), s);
    final read = Settings.fromJson({
      'layoutBounds': {
        for (var i = 0; i < 12; i++)
          'L$i': {
            'widget': [0, i, 0, 312, 112, 96],
          },
        'old': {
          'widget': [1, 2, 320, 120],
        },
        'bad': {
          'widget': [1, 2],
        },
        'x' * (maxLayoutKeyLength + 1): {
          'widget': [0, 1, 2, 3, 4, 96],
        },
      },
    });
    expect(read.layoutBounds.length, maxRememberedLayouts);
    expect(read.layoutBounds.keys.last, 'L11');
    expect(read.layoutBounds.containsKey('old'), isFalse);
    expect(read.layoutBounds.containsKey('bad'), isFalse);
  });

  test('the frame tells the runner whether to stick to the edges', () {
    const on = FrameSpec.dashboard(dark: false);
    const off = FrameSpec.dashboard(dark: false, snapEdges: false);
    expect(on.toMap()['snapEdges'], isTrue);
    expect(off.toMap()['snapEdges'], isFalse);
    expect(on == off, isFalse, reason: 'a change is sent to the runner');
    expect(Settings.fromJson(const {}).snapEdges, isTrue);
    expect(
      Settings.fromJson(const Settings(snapEdges: false).toJson()).snapEdges,
      isFalse,
    );
  });
}

extension on MonitorInfo {
  /// The same monitor with its left edge at [left].
  MonitorInfo copyAt(double left) {
    final d = Offset(left - frame.left, 0);
    return MonitorInfo(
      frame: frame.shift(d),
      work: work.shift(d),
      dpi: dpi,
      primary: primary,
    );
  }
}
