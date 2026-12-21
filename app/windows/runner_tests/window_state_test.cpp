// Tests of the widget switch's window state and the widget's resize hit
// test (runner/window_state.h, runner/widget_hit.h).
#include <cmath>
#include <cstdio>
#include <cstdlib>

#include "widget_hit.h"
#include "window_state.h"

namespace {

WINDOWPLACEMENT Placement(UINT show, UINT flags, RECT normal) {
  WINDOWPLACEMENT p{};
  p.length = sizeof(p);
  p.showCmd = show;
  p.flags = flags;
  p.rcNormalPosition = normal;
  return p;
}

}  // namespace

int WindowStateTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL window_state: %s\n", what);
      ++failures;
    }
  };
  const RECT pre{300, 180, 1650, 1020};  // the dashboard before a snap
  const RECT widget{1050, 450, 1530, 630};  // the widget's rect, just set
  // A 1920x1080 monitor with a 48 px taskbar on top / on the left.
  const RECT monitor{0, 0, 1920, 1080};
  const RECT work_top{0, 48, 1920, 1080};
  const RECT work_left{48, 0, 1920, 1080};

  // Placement coordinates: workspace (relative to the work area) for a
  // normal top-level window, screen for a WS_EX_TOOLWINDOW one (the widget).
  {
    const POINT o = PlacementOrigin(0, work_top, monitor);
    check(o.x == 0 && o.y == 48, "dashboard, taskbar on top: 0,48");
    const POINT l = PlacementOrigin(0, work_left, monitor);
    check(l.x == 48 && l.y == 0, "dashboard, taskbar on the left: 48,0");
    const POINT t = PlacementOrigin(WS_EX_TOOLWINDOW, work_top, monitor);
    check(t.x == 0 && t.y == 0, "tool window, taskbar on top: screen");
    const POINT tl = PlacementOrigin(WS_EX_TOOLWINDOW | WS_EX_LAYERED,
                                     work_left, monitor);
    check(tl.x == 0 && tl.y == 0, "tool window, taskbar on the left: screen");
  }

  // A normal window: its restore rect already follows it.
  check(!PlacementAt(Placement(SW_SHOWNORMAL, 0, pre), widget, POINT{0, 0},
                     false),
        "normal: left alone");
  // Snapped: Windows keeps it arranged while hidden and showing it
  // (SW_SHOWNOACTIVATE) restores the pre-snap rect over the widget's. The
  // restore rect becomes the widget's rect and it stays hidden. The widget
  // is a tool window by then: screen coordinates, whatever the taskbar.
  for (const RECT& work : {work_top, work_left}) {
    const auto p =
        PlacementAt(Placement(SW_SHOWNORMAL, 0, pre), widget,
                    PlacementOrigin(WS_EX_TOOLWINDOW, work, monitor), true);
    check(p.has_value(), "snapped: synced");
    if (p) {
      check(::EqualRect(&p->rcNormalPosition, &widget),
            "snapped: restore rect = the widget's screen rect");
      check(p->showCmd == SW_HIDE, "snapped: stays hidden");
    }
  }
  // A normal window would get workspace coordinates.
  {
    const auto p = PlacementAt(Placement(SW_SHOWNORMAL, 0, pre), widget,
                               PlacementOrigin(0, work_left, monitor), true);
    const RECT want{1002, 450, 1482, 630};
    check(p && ::EqualRect(&p->rcNormalPosition, &want),
          "normal window, taskbar on the left: workspace coordinates");
  }
  // Left maximized (GetWindowPlacement reports flags 0): never restores
  // maximized, restores to the widget.
  {
    const auto p = PlacementAt(Placement(SW_SHOWMAXIMIZED, 0, pre), widget,
                               POINT{0, 0}, false);
    check(p.has_value(), "maximized: synced");
    if (p) {
      check(::EqualRect(&p->rcNormalPosition, &widget),
            "maximized: restore rect = widget rect");
      check((p->flags & WPF_RESTORETOMAXIMIZED) == 0,
            "maximized: never restores maximized");
      check(p->showCmd == SW_HIDE, "maximized: stays hidden");
    }
  }

  // Arranged: a normal-state window that is not where its placement says.
  // Workspace coordinates are relative to the work area (taskbar on top:
  // origin 0,48).
  const POINT origin{0, 48};
  const RECT normal_ws{300, 132, 1650, 972};  // = pre in screen coordinates
  check(!LooksArranged(pre, normal_ws, origin, false, false),
        "at its normal rect: not arranged");
  check(LooksArranged(RECT{300, 48, 1650, 2097}, normal_ws, origin, false,
                      false),
        "vertical snap: arranged");
  check(LooksArranged(RECT{0, 48, 1920, 1080}, normal_ws, origin, false,
                      false),
        "half/quarter snap: arranged");
  check(!LooksArranged(RECT{0, 0, 1920, 1080}, normal_ws, origin, true, false),
        "maximized is not arranged");
  // The widget (a tool window) at its normal rect: screen coordinates, so
  // with the taskbar on top it is still not arranged.
  check(!LooksArranged(
            widget, widget,
            PlacementOrigin(WS_EX_TOOLWINDOW, work_top, monitor), false,
            false),
        "tool window at its normal rect: not arranged");
  check(!LooksArranged(RECT{-32000, -32000, -31840, -31972}, normal_ws, origin,
                       false, true),
        "minimized is not arranged");
  return failures;
}

int WidgetHitTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL widget_hit: %s\n", what);
      ++failures;
    }
  };
  // The widget's design: 320x120, card inset 4, radius 22.
  for (double dpr : {1.0, 1.5, 2.0}) {
    for (double logical_w : {240.0, 320.0, 640.0}) {
      const LONG w = static_cast<LONG>(std::lround(logical_w * dpr));
      const LONG h = static_cast<LONG>(std::lround(logical_w / 320 * 120 * dpr));
      const WidgetShape shape = WidgetShapeFor(w, dpr, 320, 4, 22);
      const double k = w / 320.0;  // physical px per design unit
      const double inset = 4 * k, r = 22 * k;
      auto at = [&](double x, double y) {
        return WidgetHit(POINT{static_cast<LONG>(std::lround(x)),
                               static_cast<LONG>(std::lround(y))},
                         w, h, shape);
      };
      // On the straight edges: edge codes.
      check(at(w / 2.0, inset) == HTTOP, "top edge");
      check(at(w / 2.0, h - inset) == HTBOTTOM, "bottom edge");
      check(at(inset, h / 2.0) == HTLEFT, "left edge");
      check(at(w - inset, h / 2.0) == HTRIGHT, "right edge");
      // Just inside and just outside the outline, within the band.
      check(at(w / 2.0, inset + 3 * dpr) == HTTOP, "top, inside the band");
      check(at(w / 2.0, inset - 2 * dpr) == HTTOP, "top, outside the band");
      // Well inside: content (drag), not resize.
      check(at(w / 2.0, inset + 12 * dpr) == HTCLIENT, "inside: content");
      check(at(w / 2.0, h / 2.0) == HTCLIENT, "centre: content");
      // On the corner arcs (45 degrees): corner codes.
      const double d = r * (1 - std::sqrt(0.5));
      check(at(inset + d, inset + d) == HTTOPLEFT, "top-left arc");
      check(at(w - inset - d, inset + d) == HTTOPRIGHT, "top-right arc");
      check(at(inset + d, h - inset - d) == HTBOTTOMLEFT, "bottom-left arc");
      check(at(w - inset - d, h - inset - d) == HTBOTTOMRIGHT,
            "bottom-right arc");
      // The square corner outside the arc, beyond the band: not a resize
      // zone (the old rectangle made it one).
      check(at(inset + 1, inset + 1) == HTCLIENT, "outside the arc: none");
      check(at(1, 1) == HTCLIENT, "window corner: none");
      // Where the arc meets the straight edge: still the corner.
      check(at(inset + r * 0.5, inset + 1 * dpr) == HTTOPLEFT ||
                at(inset + r * 0.5, inset + 1 * dpr) == HTTOP,
            "arc end: corner or edge");
    }
  }
  // The band follows the display scale: 6 logical px inside at 2x is 12
  // physical px.
  {
    const WidgetShape s2 = WidgetShapeFor(640, 2.0, 320, 4, 22);
    check(WidgetHit(POINT{320, 8 + 11}, 640, 240, s2) == HTTOP,
          "2x: band 6 logical inside");
    check(WidgetHit(POINT{320, 8 + 14}, 640, 240, s2) == HTCLIENT,
          "2x: past the band");
  }
  return failures;
}

int WidgetMaxTrackTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL widget_max_track: %s\n", what);
      ++failures;
    }
  };
  const double aspect = 320.0 / 120.0;
  // 1280x480 logical at 150 % on a 3840x2088 work area: the limit itself.
  {
    const SIZE m = WidgetMaxTrack(1920, 720, 3840, 2088, aspect);
    check(m.cx == 1920 && m.cy == 720, "4k 150%: 1920x720");
  }
  // 1366x768 at 125 % (1366x728 work area): 1600x600 would not fit; the
  // work area's width, in the widget proportions.
  {
    const SIZE m = WidgetMaxTrack(1600, 600, 1366, 728, aspect);
    check(m.cx == 1366 && m.cy == 512, "1366x768 125%: the screen width");
  }
  // Portrait 1080x1920 at 200 %: 2560x960 limited to 1080 wide.
  {
    const SIZE m = WidgetMaxTrack(2560, 960, 1080, 1872, aspect);
    check(m.cx == 1080 && m.cy == 405, "portrait 200%: the screen width");
  }
  // A very short work area: the height decides.
  {
    const SIZE m = WidgetMaxTrack(1920, 720, 3840, 300, aspect);
    check(m.cx == 800 && m.cy == 300, "short work area: the height");
  }
  // No aspect: each side on its own.
  {
    const SIZE m = WidgetMaxTrack(1920, 720, 1000, 500, 0);
    check(m.cx == 1000 && m.cy == 500, "no aspect: per side");
  }
  return failures;
}

int WidgetSizingTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL widget_sizing: %s\n", what);
      ++failures;
    }
  };
  const double aspect = 320.0 / 120.0;
  const UINT edges[] = {WMSZ_LEFT,    WMSZ_RIGHT,      WMSZ_TOP,
                        WMSZ_BOTTOM,  WMSZ_TOPLEFT,    WMSZ_TOPRIGHT,
                        WMSZ_BOTTOMLEFT, WMSZ_BOTTOMRIGHT};
  // Work areas whose width / aspect rounds up (1364: 511.5 -> 512, and
  // 512 * 8 / 3 = 1365.3 -> 1365) or not (1366), at 150 % limits.
  for (const LONG work_w : {1364L, 1366L, 1365L, 1093L}) {
    const SIZE max = WidgetMaxTrack(1920, 720, work_w, 1400, aspect);
    for (const UINT e : edges) {
      // Dragged well past the limit (Windows clamps the dragged side to
      // the max track size first; the other side then follows here).
      const bool horizontal = e == WMSZ_LEFT || e == WMSZ_RIGHT;
      const bool vertical = e == WMSZ_TOP || e == WMSZ_BOTTOM;
      RECT r{100, 100, 100 + (vertical ? 300 : max.cx),
             100 + (horizontal ? 100 : max.cy)};
      const RECT out = AspectSized(r, e, aspect, max);
      const LONG w = out.right - out.left, h = out.bottom - out.top;
      char what[96];
      std::snprintf(what, sizeof(what), "work %ld edge %u: %ldx%ld <= %ldx%ld",
                    work_w, e, w, h, max.cx, max.cy);
      check(w <= max.cx && h <= max.cy, what);
      check(std::abs(w - h * aspect) <= 1.5, "keeps the proportions");
      // The side opposite the dragged one stays put.
      const bool left = e == WMSZ_LEFT || e == WMSZ_TOPLEFT ||
                        e == WMSZ_BOTTOMLEFT;
      const bool top = e == WMSZ_TOP || e == WMSZ_TOPLEFT ||
                       e == WMSZ_TOPRIGHT;
      check(left ? out.right == r.right : out.left == r.left, "x anchor");
      check(top ? out.bottom == r.bottom : out.top == r.top, "y anchor");
    }
  }
  // Inside the limits: as before (width decides, except a vertical drag).
  {
    const SIZE max{1920, 720};
    const RECT a = AspectSized(RECT{0, 0, 640, 100}, WMSZ_RIGHT, aspect, max);
    check(a.bottom == 240, "right edge: height follows");
    const RECT b = AspectSized(RECT{0, 0, 100, 240}, WMSZ_BOTTOM, aspect, max);
    check(b.right == 640, "bottom edge: width follows");
    const RECT c =
        AspectSized(RECT{0, 0, 640, 999}, WMSZ_TOPLEFT, aspect, max);
    check(c.top == 999 - 240 && c.left == 0, "corner: from the width");
  }
  return failures;
}

int WidgetReachableTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL widget_reachable: %s\n", what);
      ++failures;
    }
  };
  auto eq = [](RECT a, RECT b) {
    return a.left == b.left && a.top == b.top && a.right == b.right &&
           a.bottom == b.bottom;
  };
  auto at = [](LONG x, LONG y) { return RECT{x, y, x + 480, y + 180}; };
  // 150 %: 480x180 window, card 6 px in: 468x168 card. Keep 156 x 84.
  const double inset = 6;
  const RECT one[] = {{0, 0, 3840, 2088}};
  // Fully inside, or partly out but enough in: left alone.
  check(eq(KeepWidgetReachable(at(100, 100), inset, one, 1), at(100, 100)),
        "inside stays");
  // Recovery after a display change or on show: a card on no work area
  // comes back fully inside the nearest one; otherwise the drag rule.
  {
    const RECT r = RecoverWidget(at(-5000, 600), inset, one, 1);
    check(r.left + inset == 0 && r.top == 600 && r.right - r.left == 480,
          "off every work area: fully inside, size kept");
    check(eq(RecoverWidget(at(-300, 100), inset, one, 1), at(-300, 100)),
          "partly in: the drag rule (left alone)");
    const RECT two[] = {{0, 0, 3840, 2088}, {3840, -185, 5280, 2327}};
    const RECT f = RecoverWidget(at(6000, 3000), inset, two, 2);
    check(f.right - inset == 5280 && f.bottom - inset == 2327,
          "fully inside the nearest work area");
  }
  check(eq(KeepWidgetReachable(at(-300, 100), inset, one, 1), at(-300, 100)),
        "a third in at the left stays");
  // Too far out on each side: back until exactly the minimum shows.
  {
    const RECT r = KeepWidgetReachable(at(-1000, 100), inset, one, 1);
    check(r.right - inset == 156 && r.top == 100 && r.right - r.left == 480,
          "left edge: a third of the card in, size kept");
  }
  {
    const RECT r = KeepWidgetReachable(at(5000, 100), inset, one, 1);
    check(r.left + inset == 3840 - 156, "right edge");
  }
  {
    const RECT r = KeepWidgetReachable(at(100, -900), inset, one, 1);
    check(r.bottom - inset == 84 && r.left == 100, "top edge: half in");
  }
  {
    const RECT r = KeepWidgetReachable(at(100, 4000), inset, one, 1);
    check(r.top + inset == 2088 - 84, "bottom edge (above the taskbar)");
  }
  {
    const RECT r = KeepWidgetReachable(at(-2000, -2000), inset, one, 1);
    check(r.right - inset == 156 && r.bottom - inset == 84, "corner");
  }
  // Two monitors side by side (second at 3840, 1080 tall at the top):
  // crossing the border is free, the gap below the smaller one is not.
  const RECT two[] = {{0, 0, 3840, 2088}, {3840, 0, 5760, 1040}};
  for (LONG x = 3500; x <= 3900; x += 50) {
    check(eq(KeepWidgetReachable(at(x, 200), inset, two, 2), at(x, 200)),
          "crossing to the second monitor");
  }
  {
    const RECT r = KeepWidgetReachable(at(5000, 1800), inset, two, 2);
    // Nearest fix: up onto the second monitor (760 - 6 + ... ) or left
    // onto the first; whichever is the shorter move.
    const RECT up = KeepWidgetReachable(at(5000, 1800), inset, two + 1, 1);
    const RECT left = KeepWidgetReachable(at(5000, 1800), inset, two, 1);
    const LONG dup = std::abs(up.top - 1800) + std::abs(up.left - 5000);
    const LONG dleft = std::abs(left.top - 1800) + std::abs(left.left - 5000);
    check(eq(r, dup <= dleft ? up : left), "below the smaller monitor");
    check(eq(KeepWidgetReachable(r, inset, two, 2), r), "and then stays");
  }
  // A monitor that is gone: the widget comes back to the nearest one.
  {
    const RECT r = KeepWidgetReachable(at(6000, 300), inset, one, 1);
    check(r.left + inset == 3840 - 156 && r.top == 300, "monitor removed");
  }
  // No work areas known: left alone.
  check(eq(KeepWidgetReachable(at(-9000, 0), inset, nullptr, 0),
           at(-9000, 0)),
        "no monitors");
  return failures;
}

int WidgetDpiTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL widget_dpi: %s\n", what);
      ++failures;
    }
  };
  const double aspect = 320.0 / 120.0;
  {
    // 1280x480 at 100 % dragged (or rescaled) to a 1920x1080 monitor at
    // 175 %: Windows suggests 2240x840, wider than the 1920x1032 work area.
    const SIZE max = WidgetMaxTrack(2240, 840, 1920, 1032, aspect);
    const RECT r =
        DpiChangedWidgetRect(RECT{100, 50, 100 + 2240, 50 + 840}, aspect, max);
    check(r.left == 100 && r.top == 50, "larger than the monitor: top left");
    check(r.right - r.left == 1920 && r.bottom - r.top == 720,
          "larger than the monitor: shrunk to 1920x720");
  }
  {
    // 400x150 at 125 % to 150 %: 480x180, as suggested.
    const SIZE max = WidgetMaxTrack(1920, 720, 2560, 1392, aspect);
    const RECT r = DpiChangedWidgetRect(RECT{0, 0, 480, 180}, aspect, max);
    check(r.right == 480 && r.bottom == 180, "fits: as suggested");
  }
  {
    // Each side rounded on its own: back in proportion.
    const SIZE max = WidgetMaxTrack(1920, 720, 2560, 1392, aspect);
    const RECT r = DpiChangedWidgetRect(RECT{0, 0, 467, 174}, aspect, max);
    const double h = (r.right - r.left) / aspect;
    check(std::abs((r.bottom - r.top) - h) <= 0.5, "rounding: in proportion");
    check(r.right == 467, "rounding: width kept");
  }
  return failures;
}
