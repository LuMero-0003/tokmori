// Tests of the edge snapping of a dragged or resized window
// (runner/edge_snap.h) and how it combines with the widget's reach check
// (runner/widget_hit.h).
#include <cstdio>

#include "edge_snap.h"
#include "widget_hit.h"

namespace {

bool Same(const RECT& a, const RECT& b) {
  return a.left == b.left && a.top == b.top && a.right == b.right &&
         a.bottom == b.bottom;
}

RECT Moved(RECT r, LONG dx, LONG dy) {
  return RECT{r.left + dx, r.top + dy, r.right + dx, r.bottom + dy};
}

}  // namespace

int EdgeSnapTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL edge_snap: %s\n", what);
      ++failures;
    }
  };
  // Left: 1920x1080 at 100 % with the taskbar at the bottom; right:
  // 2560x1440 with the taskbar on its left.
  const RECT works[] = {{0, 0, 1920, 1032}, {1968, 0, 4480, 1440}};
  const EdgeInsets none{};
  const LONG th = 12;
  const RECT w{500, 400, 820, 520};  // 320x120

  check(Same(SnapToEdges(w, none, works, 2, th), w), "far from edges: kept");
  {
    const RECT r = SnapToEdges(Moved(w, -490, 0), none, works, 2, th);
    check(r.left == 0 && r.top == 400, "10 px from the left edge: on it");
  }
  {
    const RECT r = SnapToEdges(Moved(w, -487, 0), none, works, 2, th);
    check(r.left == 13, "13 px away: free");
    const RECT o = SnapToEdges(Moved(w, -512, 0), none, works, 2, th);
    check(o.left == 0, "12 px past the edge: back on it");
    const RECT p = SnapToEdges(Moved(w, -513, 0), none, works, 2, th);
    check(p.left == -13, "13 px past: free (dragging on lets go)");
  }
  {
    // Bottom right corner, both axes at once (the taskbar's top edge).
    const RECT r = SnapToEdges(RECT{1590, 905, 1910, 1025}, none, works, 2, th);
    check(r.right == 1920 && r.bottom == 1032, "corner: right and bottom");
  }
  {
    // Between the monitors: the left monitor's right edge, the right
    // monitor's work area (behind its taskbar) on the other side.
    const RECT a = SnapToEdges(RECT{1595, 300, 1915, 420}, none, works, 2, th);
    check(a.right == 1920, "inner edge, left monitor's side");
    const RECT b = SnapToEdges(RECT{1975, 300, 2295, 420}, none, works, 2, th);
    check(b.left == 1968, "inner edge, against the right one's taskbar");
  }
  {
    // A monitor the window is not beside along that axis does not count:
    // the right monitor's bottom (1440) is not an edge for a window on
    // the left one at x 500.
    const RECT r = SnapToEdges(RECT{500, 1312, 820, 1432}, none, works, 2, th);
    check(r.top == 1312, "not beside it: no snap");
  }
  {
    // Visible edges inside the rect: the dashboard's 7 px invisible
    // borders (none at the top), the widget's card inset.
    const EdgeInsets frame{7, 0, 7, 7};
    const RECT r = SnapToEdges(RECT{-1, 5, 899, 565}, frame, works, 2, th);
    check(r.left == -7 && r.top == 0, "dashboard: its visible edge on it");
    const EdgeInsets card{8, 8, 8, 8};
    const RECT c = SnapToEdges(RECT{-3, 915, 317, 1035}, card, works, 2, th);
    check(c.left == -8 && c.bottom == 1040, "widget: its card on the edge");
  }
  {
    // The widget's reach check after the snap leaves a snapped place
    // alone: the two do not fight.
    const EdgeInsets card{8, 8, 8, 8};
    const RECT s = SnapToEdges(RECT{-3, 915, 317, 1035}, card, works, 2, th);
    check(Same(KeepWidgetReachable(s, 8, works, 2), s), "reach check agrees");
  }
  {
    // Resizing: the dragged side sticks.
    const RECT r = SnapSizingEdge(RECT{500, 400, 1912, 930}, WMSZ_RIGHT, none,
                                  works, 2, th);
    check(r.right == 1920 && r.left == 500, "resize right: right edge on it");
    const RECT c = SnapSizingEdge(RECT{6, 400, 600, 620}, WMSZ_TOPLEFT, none,
                                  works, 2, th);
    check(c.left == 0 && c.top == 400, "corner resize: the side that decides");
    const RECT v = SnapSizingEdge(RECT{500, 400, 900, 1028}, WMSZ_BOTTOM, none,
                                  works, 2, th);
    check(v.bottom == 1032 && v.right == 900, "resize bottom: bottom edge");
    const RECT f = SnapSizingEdge(RECT{500, 400, 1890, 930}, WMSZ_RIGHT, none,
                                  works, 2, th);
    check(f.right == 1890, "resize far from an edge: kept");
  }
  return failures;
}
