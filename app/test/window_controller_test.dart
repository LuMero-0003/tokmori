import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';

void main() {
  const primary = Rect.fromLTWH(0, 0, 1920, 1040);
  const right = Rect.fromLTWH(1920, 0, 1280, 984);

  group('fitToWorkAreas', () {
    test('widths that a ratio cannot hit exactly still fit, no throw', () {
      // 1047 -> 960 (1920 px at 200 %): 1047 * (960 / 1047) is a hair over
      // 960.
      for (final (w, aw) in [
        (1047.0, 960.0),
        (1280.0, 1093.0),
        (1279.0, 1093.6),
        (999.0, 767.2),
        (1213.0, 864.0),
      ]) {
        for (final left in [0.0, 37.5]) {
          final area = Rect.fromLTWH(left, 0, aw, 2000);
          final r = fitToWorkAreas(Rect.fromLTWH(left + 10, 10, w, w * 3 / 8), [
            area,
          ], keepAspect: true)!;
          expect(r.width, lessThanOrEqualTo(aw), reason: '$w -> $aw');
          expect(r.left, greaterThanOrEqualTo(area.left));
          expect(r.right, lessThanOrEqualTo(area.right));
        }
        // The same on the height.
        final tall = Rect.fromLTWH(0, 0, 4000, aw * 3 / 8);
        final h = fitToWorkAreas(Rect.fromLTWH(0, 5, w, w * 3 / 8), [
          tall,
        ], keepAspect: true)!;
        expect(h.bottom, lessThanOrEqualTo(tall.bottom), reason: '$w');
        expect(h.top, greaterThanOrEqualTo(tall.top));
      }
    });

    test('a placement fully on screen is kept', () {
      const r = Rect.fromLTWH(100, 100, 900, 560);
      expect(fitToWorkAreas(r, [primary]), r);
    });

    test('a title bar above the screen is pulled back down', () {
      // y = -250 with height 560: 310 px were visible, the title bar not.
      final fitted = fitToWorkAreas(const Rect.fromLTWH(100, -250, 900, 560), [
        primary,
      ])!;
      expect(fitted.top, 0);
      expect(fitted.size, const Size(900, 560));
    });

    test('a widget hanging off an edge is moved fully inside', () {
      final fitted = fitToWorkAreas(const Rect.fromLTWH(1800, 1000, 320, 120), [
        primary,
      ])!;
      expect(fitted, const Rect.fromLTWH(1600, 920, 320, 120));
    });

    test('the display it overlaps most is used', () {
      final fitted = fitToWorkAreas(const Rect.fromLTWH(1700, 50, 900, 560), [
        primary,
        right,
      ])!;
      expect(fitted.left, 1920);
    });

    test('a window larger than the work area is shrunk to it', () {
      final fitted = fitToWorkAreas(const Rect.fromLTWH(10, 10, 4000, 3000), [
        right,
        primary,
      ])!;
      expect(fitted, primary);
    });

    test('a widget is shrunk with its proportions kept', () {
      final fitted = fitToWorkAreas(const Rect.fromLTWH(0, 0, 640, 240), [
        const Rect.fromLTWH(0, 0, 600, 1000),
      ], keepAspect: true)!;
      expect(fitted.width, closeTo(600, 0.001));
      expect(fitted.height, closeTo(225, 0.001));
      final short = fitToWorkAreas(const Rect.fromLTWH(0, 0, 640, 240), [
        const Rect.fromLTWH(0, 0, 2000, 200),
      ], keepAspect: true)!;
      expect(short.width / short.height, closeTo(640 / 240, 0.001));
      expect(short.height, closeTo(200, 0.001));
    });

    test('a disconnected display gives null (default placement)', () {
      expect(
        fitToWorkAreas(const Rect.fromLTWH(-3000, 0, 900, 560), [primary]),
        isNull,
      );
    });
  });

  test('a snapped or maximized dashboard keeps its last normal rect', () {
    bool keep(WindowMode m, {bool max = false, bool snap = false}) =>
        keepsBounds(m, maximized: max, arranged: snap, minimized: false);
    expect(keep(WindowMode.dashboard), isTrue);
    // Vertical, half or quarter snap: the rect before it is the one to
    // come back to (as Windows does when unsnapping).
    expect(keep(WindowMode.dashboard, snap: true), isFalse);
    expect(keep(WindowMode.dashboard, max: true), isFalse);
    expect(keep(WindowMode.widget), isTrue);
    expect(
      keepsBounds(
        WindowMode.dashboard,
        maximized: false,
        arranged: false,
        minimized: true,
      ),
      isFalse,
    );
  });

  test('the pin being turned on is written last', () {
    expect(pinSteps(WidgetPin.alwaysOnTop).last, ('top', true));
    expect(pinSteps(WidgetPin.desktop).last, ('bottom', true));
    expect(pinSteps(WidgetPin.alwaysOnTop).first, ('bottom', false));
  });

  test('moved after a mode switch: only a real difference counts', () {
    const placed = Rect.fromLTWH(100, 100, 480, 180);
    expect(movedSince(placed, placed), isFalse);
    expect(
      movedSince(placed, const Rect.fromLTWH(100.4, 99.6, 480.5, 180)),
      isFalse,
      reason: 'rounding to physical pixels',
    );
    expect(movedSince(placed, const Rect.fromLTWH(100, 100, 560, 210)), isTrue);
    expect(movedSince(placed, const Rect.fromLTWH(300, 100, 480, 180)), isTrue);
  });

  group('widgetSizeFrom', () {
    test('nothing saved: the default size', () {
      expect(widgetSizeFrom(null), widgetSize);
      expect(widgetSizeFrom(const [1, 2]), widgetSize);
      expect(widgetSizeFrom(const [0, 0, double.nan, 1]), widgetSize);
    });

    test('a saved size is kept, with the widget proportions', () {
      expect(widgetSizeFrom(const [10, 10, 480, 180]), const Size(480, 180));
      // Height follows the width.
      expect(widgetSizeFrom(const [10, 10, 400, 300]), const Size(400, 150));
    });

    test('clamped to the limits', () {
      expect(widgetSizeFrom(const [0, 0, 100, 40]), widgetMinSize);
      expect(widgetSizeFrom(const [0, 0, 3000, 900]), widgetMaxSize);
    });

    test('up to twice the earlier 640x240, in the widget proportions', () {
      expect(widgetMaxSize, const Size(1280, 480));
      expect(widgetMaxSize.width / widgetMaxSize.height, widgetAspect);
      // Above the old limit: kept.
      expect(widgetSizeFrom(const [0, 0, 960, 360]), const Size(960, 360));
      expect(widgetSizeFrom(const [0, 0, 1280, 480]), const Size(1280, 480));
    });

    test('a large saved widget still fits a small screen', () {
      // 1366x768 at 125 %: a 1093x584 logical work area.
      const small = Rect.fromLTWH(0, 0, 1093, 584);
      final s = widgetSizeFrom(const [0, 0, 1280, 480]);
      final r = fitToWorkAreas(Rect.fromLTWH(200, 100, s.width, s.height), [
        small,
      ], keepAspect: true)!;
      expect(small.contains(r.topLeft) && r.right <= small.right, isTrue);
      expect(r.bottom <= small.bottom, isTrue);
      expect(r.width / r.height, closeTo(widgetAspect, 0.01));
    });
  });

  group('widget size reset', () {
    test('back to 320x120 at the same top left', () {
      expect(
        resetWidgetRect(const Rect.fromLTWH(100, 200, 480, 180), [primary]),
        const Rect.fromLTWH(100, 200, 320, 120),
      );
    });
    test('a widget hanging off the left edge stays visible', () {
      // 240 px of a 640 px widget were visible at x = -400.
      expect(
        resetWidgetRect(const Rect.fromLTWH(-400, 300, 640, 240), [primary]),
        const Rect.fromLTWH(0, 300, 320, 120),
      );
    });
    test('on a monitor that is gone: moved to the nearest one', () {
      expect(
        resetWidgetRect(const Rect.fromLTWH(3400, 100, 640, 240), [
          primary,
          right,
        ]),
        const Rect.fromLTWH(2880, 100, 320, 120),
      );
      expect(
        resetWidgetRect(const Rect.fromLTWH(3400, 100, 640, 240), [primary]),
        const Rect.fromLTWH(1600, 100, 320, 120),
      );
    });
    test('kept on screen', () {
      expect(
        resetWidgetRect(const Rect.fromLTWH(1700, 980, 200, 75), [primary]),
        const Rect.fromLTWH(1600, 920, 320, 120),
      );
    });
  });
}
