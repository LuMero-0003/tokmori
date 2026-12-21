import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:tokmori/desktop/native_shell.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';
import 'package:window_manager/window_manager.dart';

import 'window_controller_flush_test.dart' show FakeWindow;

/// The runner never answers "snapped" (not snapped), sync enough.
class _Shell extends NativeShell {
  @override
  Future<bool> windowArranged() async => false;
  @override
  Future<void> setFrame(FrameSpec spec, {bool force = false}) async {}
  @override
  Future<void> syncPlacement() async {}
}

/// Two monitors side by side, then only the left one (the right one
/// turned off).
const _left = Rect.fromLTWH(0, 0, 1920, 1040);
const _right = Rect.fromLTWH(1920, 0, 2560, 1400);

class _Desk {
  List<Rect> works = [_left, _right];
  String get key => works.length == 2 ? 'two' : 'one';
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 700));

/// Past a display change's wait (500 ms) and the quiet after the window
/// is placed for the new layout (600 ms).
Future<void> _displaysSettled() =>
    Future<void>.delayed(const Duration(milliseconds: 1200));

Future<void> _moved(FakeWindow w, Rect to) async {
  w.rect = to;
  await w.listener!(
    WindowMovedEvent(
      windowId: 1,
      newPosition: na.Point(x: to.left, y: to.top),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ({WindowController c, FakeWindow w, _Desk desk, Settings Function() s}) make({
    Settings initial = const Settings(),
  }) {
    final w = FakeWindow();
    final desk = _Desk();
    var settings = initial;
    final c = WindowController(
      w,
      shell: _Shell(),
      frameFor: (m) => m == WindowMode.widget
          ? const FrameSpec.widget(
              dark: false,
              resizable: true,
              aspect: widgetAspect,
              minSize: widgetMinSize,
              maxSize: widgetMaxSize,
            )
          : const FrameSpec.dashboard(dark: false),
      readSettings: () => settings,
      writeSettings: (s) async => settings = s,
      onVisibilityChanged: (_) {},
      workAreas: () => desk.works,
      primaryWorkArea: () => _left,
      layoutKey: () => desk.key,
    );
    addTearDown(c.dispose);
    return (c: c, w: w, desk: desk, s: () => settings);
  }

  test('a move Windows makes when a monitor goes away does not replace the '
      'place the user chose on that layout', () async {
    final t = make();
    await t.c.place(WindowMode.widget);
    await _settle();
    // The user puts the widget on the right monitor.
    await _moved(t.w, const Rect.fromLTWH(3000, 800, 480, 180));
    await _settle();
    // The right monitor turns off: Windows moves the widget onto the left.
    t.desk.works = [_left];
    await _moved(t.w, const Rect.fromLTWH(1000, 500, 480, 180));
    await _settle();
    // The monitor comes back: the widget returns to where the user put it.
    t.desk.works = [_left, _right];
    t.c.onDisplayChanged();
    await _settle();
    expect(t.w.rect, const Rect.fromLTWH(3000, 800, 480, 180));
    // Saved for each layout: the one-monitor place was never the user's.
    expect(t.s().layoutBounds['two']!['widget'], [3000.0, 800.0, 480.0, 180.0]);
    expect(t.s().layoutBounds['one'], isNull);
    expect(t.s().bounds['widget'], [3000.0, 800.0, 480.0, 180.0]);
  });

  test('a place the user chooses on each layout comes back with it', () async {
    final t = make();
    await t.c.place(WindowMode.dashboard);
    await _settle();
    await _moved(t.w, const Rect.fromLTWH(2200, 100, 900, 560));
    await _settle();
    t.desk.works = [_left];
    t.c.onDisplayChanged();
    await _moved(t.w, const Rect.fromLTWH(600, 100, 900, 560));
    await _displaysSettled();
    // Now on one monitor the user moves it again: saved for that layout.
    await _moved(t.w, const Rect.fromLTWH(40, 300, 900, 560));
    await _settle();
    expect(t.s().layoutBounds['one']!['dashboard'], [
      40.0,
      300.0,
      900.0,
      560.0,
    ]);
    t.desk.works = [_left, _right];
    t.c.onDisplayChanged();
    await _settle();
    expect(t.w.rect, const Rect.fromLTWH(2200, 100, 900, 560));
    t.desk.works = [_left];
    t.c.onDisplayChanged();
    await _settle();
    expect(t.w.rect, const Rect.fromLTWH(40, 300, 900, 560));
  });

  test('bounds saved before 0.3.6 (one rect per mode) are where a layout '
      'with nothing of its own starts', () async {
    final t = make(
      initial: const Settings(
        bounds: {
          'widget': [500, 400, 400, 150],
        },
      ),
    );
    await t.c.place(WindowMode.widget);
    expect(t.w.rect, const Rect.fromLTWH(500, 400, 400, 150));
  });

  test('a mode switch restores the place for the current layout', () async {
    final t = make(
      initial: const Settings(
        bounds: {
          'widget': [100, 100, 320, 120],
        },
        layoutBounds: {
          'one': {
            'widget': [900, 700, 320, 120],
          },
          'two': {
            'widget': [3000, 900, 320, 120],
          },
        },
      ),
    );
    t.desk.works = [_left];
    await t.c.place(WindowMode.widget);
    expect(t.w.rect, const Rect.fromLTWH(900, 700, 320, 120));
  });

  group('after the displays change', () {
    test('a dashboard larger than the new resolution is shrunk into it, '
        'never below its minimum', () async {
      final t = make();
      await t.c.place(WindowMode.dashboard);
      await _settle();
      await _moved(t.w, const Rect.fromLTWH(300, 200, 1400, 820));
      await _settle();
      // 1920x1080 -> 1280x720: Windows leaves the window as it was.
      t.desk.works = [const Rect.fromLTWH(0, 0, 1280, 680)];
      t.c.onDisplayChanged();
      await _displaysSettled();
      expect(t.w.rect, const Rect.fromLTWH(0, 0, 1280, 680));
      // Saved size kept for its layout: back to it when the layout returns.
      t.desk.works = [_left, _right];
      t.c.onDisplayChanged();
      await _displaysSettled();
      expect(t.w.rect, const Rect.fromLTWH(300, 200, 1400, 820));
    });

    test('a widget hanging off a work area that changed is brought fully '
        'inside, on the monitor it is on', () async {
      final t = make();
      await t.c.place(WindowMode.widget);
      await _settle();
      await _moved(t.w, const Rect.fromLTWH(4100, 1250, 400, 150));
      await _settle();
      // The right monitor's taskbar grows (same layout key).
      t.desk.works = [_left, const Rect.fromLTWH(1920, 0, 2560, 1300)];
      t.c.onDisplayChanged();
      await _displaysSettled();
      expect(t.w.rect, const Rect.fromLTWH(4080, 1150, 400, 150));
    });

    test(
      'a widget on a layout it was never placed on keeps the size the '
      'user chose, within its limits, at the place Windows gave it',
      () async {
        final t = make(
          initial: const Settings(
            bounds: {
              'widget': [3000, 800, 480, 180],
            },
          ),
        );
        t.desk.works = [_left];
        await t.c.place(WindowMode.widget);
        await _settle();
        // A scale change left it a little off its size and partly off screen.
        t.w.rect = const Rect.fromLTWH(1700, 900, 479, 181);
        t.desk.works = [const Rect.fromLTWH(0, 0, 1536, 832)];
        t.c.onDisplayChanged();
        await _displaysSettled();
        expect(t.w.rect, const Rect.fromLTWH(1056, 652, 480, 180));
      },
    );

    test('a window shown from the tray is brought inside first', () async {
      final t = make();
      await t.c.place(WindowMode.widget);
      await _settle();
      t.c.hide();
      // Moved while hidden, onto a place now off the screens.
      t.w.rect = const Rect.fromLTWH(5000, 300, 320, 120);
      t.c.show();
      expect(t.w.rect, const Rect.fromLTWH(4160, 300, 320, 120));
    });

    test('settleRect: the widget at its saved width, the dashboard at its '
        'size unless the screen is smaller', () {
      const area = Rect.fromLTWH(0, 0, 1000, 600);
      expect(
        settleRect(
          const Rect.fromLTWH(10, 10, 300, 100),
          const Size(5000, 10),
          WindowMode.widget,
          [area],
        ),
        Rect.fromLTWH(0, 10, 1000, 1000 / widgetAspect),
      );
      expect(
        settleRect(
          const Rect.fromLTWH(10, 10, 300, 100),
          const Size(100, 10),
          WindowMode.widget,
          [area],
        ).size,
        widgetMinSize,
      );
      expect(
        settleRect(
          const Rect.fromLTWH(10, 10, 300, 100),
          const Size(500, 300),
          WindowMode.dashboard,
          [area],
        ),
        Rect.fromLTWH(10, 10, dashboardMinSize.width, dashboardMinSize.height),
      );
      expect(
        settleRect(
          const Rect.fromLTWH(-3000, 0, 900, 560),
          const Size(900, 560),
          WindowMode.dashboard,
          [const Rect.fromLTWH(0, 0, 600, 400)],
        ),
        const Rect.fromLTWH(0, 0, 600, 400),
      );
    });
  });

  group('layoutKeyOf', () {
    const a = (
      frame: Rect.fromLTWH(0, 0, 1536, 864),
      scale: 1.25,
      primary: true,
    );
    const b = (
      frame: Rect.fromLTWH(1536, 0, 2560, 1440),
      scale: 1.0,
      primary: false,
    );
    test('the same monitors in any order give the same key', () {
      expect(layoutKeyOf([a, b]), layoutKeyOf([b, a]));
      expect(layoutKeyOf([a, b]), '0,0,1920x1080@125p;1536,0,2560x1440@100');
    });
    test('a monitor off, another scale or resolution: another key', () {
      final both = layoutKeyOf([a, b]);
      expect(layoutKeyOf([a]), isNot(both));
      expect(
        layoutKeyOf([
          (
            frame: const Rect.fromLTWH(0, 0, 1280, 720),
            scale: 1.5,
            primary: true,
          ),
          b,
        ]),
        isNot(both),
      );
      expect(
        layoutKeyOf([
          a,
          (
            frame: const Rect.fromLTWH(1536, 0, 1920, 1080),
            scale: 1.0,
            primary: false,
          ),
        ]),
        isNot(both),
      );
    });
  });

  test(
    'at most $maxRememberedLayouts layouts are kept, the oldest dropped',
    () {
      var layouts = <String, Map<String, List<double>>>{};
      for (var i = 0; i < maxRememberedLayouts + 3; i++) {
        layouts = rememberLayoutBounds(layouts, 'L$i', 'widget', [
          i * 1.0,
          0,
          320,
          120,
        ]);
      }
      expect(layouts.length, maxRememberedLayouts);
      expect(layouts.keys.first, 'L3');
      // Using an old one again makes it the most recent.
      layouts = rememberLayoutBounds(layouts, 'L3', 'dashboard', [
        0,
        0,
        900,
        560,
      ]);
      expect(layouts.keys.last, 'L3');
      expect(layouts['L3']!.keys, containsAll(['widget', 'dashboard']));
    },
  );

  test('saved layouts read back; damaged entries and extra layouts are '
      'dropped', () {
    final s = const Settings().copyWith(
      layoutBounds: {
        'a': {
          'widget': [1, 2, 320, 120],
        },
        'b': {
          'dashboard': [3, 4, 900, 560],
        },
      },
    );
    expect(Settings.fromJson(s.toJson()), s);
    final read = Settings.fromJson({
      'layoutBounds': {
        for (var i = 0; i < 12; i++)
          'L$i': {
            'widget': [i, 0, 320, 120],
          },
        'bad': {
          'widget': [1, 2],
        },
        'x' * (maxLayoutKeyLength + 1): {
          'widget': [1, 2, 3, 4],
        },
      },
    });
    expect(read.layoutBounds.length, maxRememberedLayouts);
    expect(read.layoutBounds.keys.last, 'L11');
    expect(read.layoutBounds.containsKey('bad'), isFalse);
  });

  test('the frame tells the runner whether to stick to the edges', () {
    const on = FrameSpec.dashboard(dark: false);
    const off = FrameSpec.dashboard(dark: false, snapEdges: false);
    expect(on.toMap()['snapEdges'], isTrue);
    expect(off.toMap()['snapEdges'], isFalse);
    expect(on == off, isFalse, reason: 'a change is sent to the runner');
    const widget = FrameSpec.widget(
      dark: false,
      resizable: true,
      aspect: widgetAspect,
      minSize: widgetMinSize,
      maxSize: widgetMaxSize,
      snapEdges: false,
    );
    expect(widget.toMap()['snapEdges'], isFalse);
    expect(Settings.fromJson(const {}).snapEdges, isTrue);
    expect(
      Settings.fromJson(const Settings(snapEdges: false).toJson()).snapEdges,
      isFalse,
    );
  });
}
