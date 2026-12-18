import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';

void main() {
  const primary = Rect.fromLTWH(0, 0, 1920, 1040);
  const right = Rect.fromLTWH(1920, 0, 1280, 984);

  group('fitToWorkAreas', () {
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

    test('a disconnected display gives null (default placement)', () {
      expect(
        fitToWorkAreas(const Rect.fromLTWH(-3000, 0, 900, 560), [primary]),
        isNull,
      );
    });
  });

  test('the pin being turned on is written last', () {
    expect(pinSteps(WidgetPin.alwaysOnTop).last, ('top', true));
    expect(pinSteps(WidgetPin.desktop).last, ('bottom', true));
    expect(pinSteps(WidgetPin.alwaysOnTop).first, ('bottom', false));
  });
}
