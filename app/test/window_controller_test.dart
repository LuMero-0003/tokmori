import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/widget_page.dart' show WidgetLayout;
import 'package:tokmori/desktop/window_controller.dart';
import 'package:tokmori/settings.dart';

import 'window_fakes.dart' show monitor;

void main() {
  final primary = monitor(const Rect.fromLTWH(0, 0, 1920, 1080));
  final right = monitor(const Rect.fromLTWH(1920, 0, 1280, 1024));

  group('fitVisible', () {
    test('widths that a ratio cannot hit exactly still fit, no throw', () {
      for (final (w, aw) in [
        (1047.0, 960.0),
        (1280.0, 1093.0),
        (1279.0, 1093.6),
        (999.0, 767.2),
        (1213.0, 864.0),
      ]) {
        for (final left in [0.0, 37.5]) {
          final m = MonitorInfo(
            frame: Rect.fromLTWH(left, 0, aw, 2000),
            work: Rect.fromLTWH(left, 0, aw, 2000),
            dpi: 96,
          );
          final r = fitVisible(
            Offset(left + 10, 10),
            Size(w, 0),
            WindowMode.widget,
            m,
          );
          expect(r.width, lessThanOrEqualTo(aw.roundToDouble()));
          expect(r.left, greaterThanOrEqualTo(left));
        }
      }
    });

    test('a place fully on screen is kept', () {
      final r = fitVisible(
        const Offset(100, 100),
        const Size(886, 553),
        WindowMode.dashboard,
        primary,
      );
      expect(r, const Rect.fromLTWH(100, 100, 886, 553));
    });

    test('a widget hanging off an edge is moved fully inside', () {
      final r = fitVisible(
        const Offset(1800, 1000),
        const Size(312, 0),
        WindowMode.widget,
        primary,
      );
      expect(r, const Rect.fromLTWH(1608, 928, 312, 112));
    });

    test('a widget is shrunk with its proportions kept, a dashboard to the '
        'work area', () {
      final small = monitor(const Rect.fromLTWH(0, 0, 1366, 768), dpi: 120);
      final w = fitVisible(
        const Offset(200, 100),
        const Size(1248, 0),
        WindowMode.widget,
        small,
      );
      expect(small.work.contains(w.topLeft), isTrue);
      expect(
        w.right <= small.work.right && w.bottom <= small.work.bottom,
        isTrue,
      );
      // The card's proportions at full size: 1248 x 448.
      expect(w.width / w.height, closeTo(1248 / 448, 0.02));
      final d = fitVisible(
        const Offset(200, 100),
        const Size(1400, 900),
        WindowMode.dashboard,
        small,
      );
      expect(d, small.work);
    });

    test('scaled by the monitor\'s DPI', () {
      final hi = monitor(const Rect.fromLTWH(0, 0, 3840, 2160), dpi: 144);
      expect(
        fitVisible(Offset.zero, const Size(312, 0), WindowMode.widget, hi),
        const Rect.fromLTWH(0, 0, 468, 168),
      );
    });
  });

  group('visibleLogicalSize', () {
    test('the widget within its limits, in proportion', () {
      expect(
        visibleLogicalSize(Size.zero, WindowMode.widget),
        const Size(312, 112),
      );
      final big = visibleLogicalSize(const Size(5000, 0), WindowMode.widget);
      expect(big.width, closeTo(1248, 0.01));
      expect(big.height, closeTo(448, 0.01));
    });
    test('the dashboard never below its minimum', () {
      expect(
        visibleLogicalSize(const Size(100, 100), WindowMode.dashboard),
        dashboardMinSize,
      );
    });
  });

  group('targetVisible', () {
    test('nothing saved: the widget at the primary\'s bottom right, the '
        'dashboard centred', () {
      final w = targetVisible(
        WindowMode.widget,
        [primary, right],
        'k',
        const Settings(),
      );
      expect(w, const Rect.fromLTWH(1580, 900, 312, 112));
      final d = targetVisible(
        WindowMode.dashboard,
        [primary, right],
        'k',
        const Settings(),
      );
      expect(d.center, primary.work.center);
    });

    test('a layout never placed on: the last place, on the same monitor, '
        'scaled to it', () {
      final s = const Settings().copyWith(
        layoutBounds: {
          'other': {
            'widget': [1, 100, 200, 312, 112, 96],
          },
        },
      );
      final hiRight = monitor(
        const Rect.fromLTWH(1920, 0, 3840, 2160),
        dpi: 192,
      );
      expect(
        targetVisible(WindowMode.widget, [primary, hiRight], 'k', s),
        const Rect.fromLTWH(2120, 400, 624, 224),
      );
      // That monitor is gone: on the primary one.
      expect(
        targetVisible(WindowMode.widget, [primary], 'k', s),
        const Rect.fromLTWH(100, 200, 312, 112),
      );
    });

    test('a saved monitor index that no longer exists is not used', () {
      final s = const Settings().copyWith(
        layoutBounds: {
          'k': {
            'widget': [3, 100, 200, 312, 112, 96],
          },
        },
      );
      final r = targetVisible(WindowMode.widget, [primary], 'k', s);
      expect(primary.work.contains(r.topLeft), isTrue);
    });
  });

  group('legacyOnPrimary (bounds saved before 0.3.6)', () {
    // nativeapi's logical space: exact on the primary monitor only.
    final hi = monitor(const Rect.fromLTWH(0, 0, 3840, 2160), dpi: 144);
    test('a rect on the primary monitor is exact', () {
      expect(
        legacyOnPrimary(const Rect.fromLTWH(100, 200, 300, 100), [hi]),
        const Offset(150, 300),
      );
    });
    // A 100% monitor left of a 150% primary: its estimated logical rect
    // overlaps the primary's, so nothing off the primary is trusted.
    final left = monitor(const Rect.fromLTWH(-1920, 0, 1920, 1080));
    final above = monitor(const Rect.fromLTWH(0, -1440, 2560, 1440));
    final side = monitor(const Rect.fromLTWH(3840, 0, 1440, 2560));
    for (final (name, mons, r) in [
      ('left', [left, hi], const Rect.fromLTWH(-1500, 100, 300, 100)),
      ('above', [above, hi], const Rect.fromLTWH(100, -900, 300, 100)),
      ('beside', [hi, side], const Rect.fromLTWH(2570, 20, 300, 100)),
      (
        'across, mostly off',
        [left, hi],
        const Rect.fromLTWH(-250, 100, 300, 100),
      ),
    ]) {
      test('off the primary ($name): not trusted', () {
        expect(legacyOnPrimary(r, mons), isNull);
      });
    }
    test('a widget whose window (with its transparent margin) reaches a '
        'hair past the primary\'s edge is still on it', () {
      final hi2 = monitor(const Rect.fromLTWH(0, 0, 3840, 2160), dpi: 144);
      const s = Settings(
        bounds: {
          'widget': [2021.3333, 1190.6667, 539.3333, 202.0],
        },
      );
      final got = targetVisible(WindowMode.widget, [hi2], 'k', s);
      // The card inside that window rect, as it was.
      expect(got.left, closeTo(2021.3333 * 1.5 + 539.3333 * 1.5 / 80, 1.5));
      expect(got.top, closeTo(1190.6667 * 1.5 + 539.3333 * 1.5 / 80, 1.5));
    });
    test('on the primary beside a mixed-scale monitor on its left', () {
      expect(
        legacyOnPrimary(const Rect.fromLTWH(100, 200, 300, 100), [left, hi]),
        const Offset(150, 300),
      );
    });
  });

  group('targetVisible from bounds saved before 0.3.6', () {
    final hi = monitor(const Rect.fromLTWH(0, 0, 3840, 2160), dpi: 144);
    final left = monitor(const Rect.fromLTWH(-1920, 0, 1920, 1080));
    test('off the primary: the default place on the primary, at that '
        'size', () {
      const s = Settings(
        bounds: {
          'dashboard': [-1500, 100, 914, 567],
        },
      );
      final key = layoutKeyOf([left, hi]);
      final got = targetVisible(WindowMode.dashboard, [left, hi], key, s);
      final def = targetVisible(
        WindowMode.dashboard,
        [left, hi],
        key,
        const Settings(),
      );
      expect(got.size, const Size(900 * 1.5, 560 * 1.5));
      expect(got.center, def.center);
    });
    test('the dashboard\'s window rect then is turned into its visible '
        'rect (no invisible borders)', () {
      const s = Settings(
        bounds: {
          'dashboard': [100, 200, 914, 567],
        },
      );
      final got = targetVisible(WindowMode.dashboard, [hi], 'k', s);
      expect(got, const Rect.fromLTWH(161, 300, 1350, 840));
    });
  });

  group('WindowGeometry', () {
    test('read from the runner\'s answer, monitors sorted', () {
      final g = WindowGeometry.fromMap({
        'monitors': [
          {
            'l': 1920, 't': 0, 'r': 3200, 'b': 1024, //
            'wl': 1920, 'wt': 0, 'wr': 3200, 'wb': 984,
            'dpi': 96, 'primary': false,
          },
          {
            'l': 0, 't': 0, 'r': 1920, 'b': 1080, //
            'wl': 0, 'wt': 0, 'wr': 1920, 'wb': 1040,
            'dpi': 120, 'primary': true,
          },
        ],
        'window': {
          'l': 10, 't': 10, 'r': 920, 'b': 580, //
          'vl': 17, 'vt': 10, 'vr': 913, 'vb': 573,
          'dpi': 120, 'visible': true, 'minimized': false,
          'maximized': false, 'arranged': true,
        },
      })!;
      expect(g.monitors.first.primary, isTrue);
      expect(g.window.visibleRect, const Rect.fromLTRB(17, 10, 913, 573));
      expect(g.window.managed, isTrue);
      expect(g.usable, isTrue);
      expect(g.layoutKey, '0,0,1920x1080@120dpip;1920,0,1280x1024@96dpi');
    });
    test('not a geometry: null', () {
      expect(WindowGeometry.fromMap(null), isNull);
      expect(WindowGeometry.fromMap({'monitors': 1}), isNull);
      expect(
        WindowGeometry.fromMap({
          'monitors': [
            {'l': 'x'},
          ],
          'window': <String, Object?>{},
        }),
        isNull,
      );
    });
    test('no monitors, or one without a work area: not usable', () {
      const w = WindowInfo(outer: Rect.zero, visibleRect: Rect.zero);
      expect(WindowGeometry(monitors: const [], window: w).usable, isFalse);
      expect(
        WindowGeometry(
          monitors: [
            primary,
            MonitorInfo(
              frame: right.frame,
              work: Rect.fromLTWH(right.frame.left, 0, 0, 0),
              dpi: 96,
            ),
          ],
          window: w,
        ).usable,
        isFalse,
      );
    });
  });

  test('a saved place: relative to its monitor, with its DPI', () {
    final p = placeOf(const Rect.fromLTWH(2000, 50, 312, 112), [
      primary,
      right,
    ]);
    expect(p.toList(), [1, 80, 50, 312, 112, 96, 0]);
    expect(SavedPlace.fromList(p.toList())!.rect, p.rect);
    // Before the sequence number: six values, seq 0.
    expect(SavedPlace.fromList(const [1, 80, 50, 312, 112, 96])!.seq, 0);
    expect(SavedPlace.fromList(const [1, 80, 50, 312, 112, 96, 4])!.seq, 4);
    expect(SavedPlace.fromList(const [1, 2, 3, 4]), isNull);
    expect(SavedPlace.fromList(const [0.5, 2, 3, 4, 5, 96]), isNull);
  });

  test('the card inset the placement assumes is the widget\'s', () {
    expect(widgetInsetRatio, WidgetLayout.outer / widgetSize.width);
  });

  test('the pin being turned on is written last', () {
    expect(pinSteps(WidgetPin.alwaysOnTop).last, ('top', true));
    expect(pinSteps(WidgetPin.desktop).last, ('bottom', true));
    expect(pinSteps(WidgetPin.alwaysOnTop).first, ('bottom', false));
  });
}
