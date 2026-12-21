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
  return failures;
}
