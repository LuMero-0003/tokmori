// Tests of the monitor snapshot and placement helpers
// (runner/display_geometry.h).
#include <cstdio>

#include "display_geometry.h"

namespace {

MonitorShot Shot(RECT m, RECT w, UINT dpi, bool primary) {
  MonitorShot s;
  s.monitor = m;
  s.work = w;
  s.dpi = dpi;
  s.primary = primary;
  return s;
}

}  // namespace

int DisplayGeometryTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL display_geometry: %s\n", what);
      ++failures;
    }
  };
  const MonitorShot a =
      Shot({0, 0, 3840, 2160}, {0, 0, 3840, 2088}, 144, true);
  const MonitorShot b =
      Shot({3840, -185, 5280, 2375}, {3840, -185, 5280, 2327}, 96, false);
  check(SameMonitors({a, b}, {b, a}), "same monitors in another order");
  check(!SameMonitors({a, b}, {a}), "a monitor turned off");
  MonitorShot scaled = a;
  scaled.dpi = 120;
  check(!SameMonitors({a, b}, {scaled, b}), "another scale");
  MonitorShot taskbar = a;
  taskbar.work.bottom = 2000;
  check(!SameMonitors({a, b}, {taskbar, b}), "another work area");
  check(SortedMonitors({b, a}).front().monitor.left == 0, "sorted by place");

  check(UsableMonitors({a, b}), "usable");
  check(!UsableMonitors({}), "no monitors: not usable");
  MonitorShot empty = b;
  empty.work = RECT{3840, 0, 3840, 0};
  check(!UsableMonitors({a, empty}), "an empty work area: not usable");

  {
    const SIZE m = CappedMinTrack(SIZE{982, 649}, 900, 600);
    check(m.cx == 900 && m.cy == 600, "min capped to a small work area");
    const SIZE n = CappedMinTrack(SIZE{982, 649}, 3840, 2088);
    check(n.cx == 982 && n.cy == 649, "min kept on a large one");
  }
  {
    // A 320 px widget's 4 px card inset: 1/80 of its width.
    const EdgeInsets in = WidgetInsetsForVisible(312, 4.0 / 320);
    check(in.left == 4 && in.bottom == 4, "widget inset from the card width");
    const EdgeInsets big = WidgetInsetsForVisible(1248, 4.0 / 320);
    check(big.left == 16, "widget inset grows with it");
  }
  {
    const EdgeInsets d{7, 0, 7, 7};
    const EdgeInsets s = ScaledInsets(d, 96, 144);
    check(s.left == 11 && s.top == 0 && s.bottom == 11, "insets scaled");
    const RECT w = WindowForVisible(RECT{0, 0, 900, 560}, s);
    check(w.left == -11 && w.top == 0 && w.right == 911 && w.bottom == 571,
          "window rect around the visible one");
  }
  {
    // A placement target must lie on a current work area (a monitor gone
    // between Dart's read and the placement makes it fail).
    const std::vector<MonitorShot> both{a, b};
    check(OnAWorkArea(RECT{100, 100, 900, 600}, both, 1), "on the primary");
    check(OnAWorkArea(RECT{4000, 0, 4500, 400}, both, 1), "on the second");
    check(!OnAWorkArea(RECT{4000, 0, 4500, 400}, {a}, 1),
          "its monitor gone: refused");
    check(!OnAWorkArea(RECT{3700, 100, 4200, 400}, both, 1),
          "across two work areas: on neither fully");
    check(OnAWorkArea(RECT{-1, 0, 900, 600}, both, 1), "within tolerance");
    check(!OnAWorkArea(RECT{0, 0, 10, 10}, {}, 1), "no monitors");
    // The dashboard's safety net acts only on a window on no work area.
    check(TouchesAWorkArea(RECT{3700, 100, 4200, 400}, both),
          "across two work areas: touches them");
    check(!TouchesAWorkArea(RECT{-5000, 600, -3600, 1400}, both),
          "off them all");
    check(!TouchesAWorkArea(RECT{4000, 0, 4500, 400}, {a}),
          "its monitor gone");
  }
  {
    check(NearlySame(RECT{0, 0, 10, 10}, RECT{1, -1, 11, 9}, 1),
          "a pixel of rounding");
    check(!NearlySame(RECT{0, 0, 10, 10}, RECT{0, 0, 13, 10}, 1),
          "a different size");
  }
  {
    // A dashboard kept fully inside the work area it is nearest to.
    const RECT work{0, 0, 1920, 1040};
    const RECT in = FitInside(RECT{1500, 900, 2400, 1460}, work);
    check(in.left == 1020 && in.top == 480 && in.right == 1920 &&
              in.bottom == 1040,
          "moved inside, size kept");
    const RECT big = FitInside(RECT{-50, -50, 3000, 2000}, work);
    check(big.left == 0 && big.top == 0 && big.right == 1920 &&
              big.bottom == 1040,
          "shrunk to it");
  }
  {
    // A partial enumeration (a monitor whose info could not be read) is
    // not a snapshot to place against.
    std::vector<MonitorShot> shots;
    check(!CompleteSnapshot(TRUE, 2, shots), "fewer than enumerated");
    shots = {a, b};
    check(CompleteSnapshot(TRUE, 2, shots), "all read");
    check(!CompleteSnapshot(FALSE, 2, shots), "enumeration failed");
  }
  return failures;
}
