#ifndef RUNNER_EDGE_SNAP_H_
#define RUNNER_EDGE_SNAP_H_

#include <windows.h>

#include <cstdlib>
#include <optional>

// What lies between a window's rect and its visible edge, per side, in
// physical px: the dashboard's invisible resize borders, the transparent
// margin around the widget's card.
struct EdgeInsets {
  LONG left = 0;
  LONG top = 0;
  LONG right = 0;
  LONG bottom = 0;
};

// Snapping distance in logical px; scaled by the monitor's DPI.
constexpr double kSnapDistance = 12.0;

namespace edge_snap {

// Keeps the smaller move [d] onto an edge within [threshold].
inline void Consider(LONG d, LONG threshold, LONG* best, bool* found) {
  if (std::labs(d) > threshold) return;
  if (!*found || std::labs(d) < std::labs(*best)) {
    *best = d;
    *found = true;
  }
}

}  // namespace edge_snap

// A window dragged to [r] (screen px, WM_MOVING), its visible edges
// [in] inside it, moved so that a visible edge within [threshold] px of a
// work area's edge lies on it: the left edge on an area's left, the right
// on its right, and so on, for any of the [n] work areas [works] the
// window is beside along that axis (so the inner edges between two
// monitors and the taskbar's side count too). Each axis on its own, so it
// sticks into corners. Nothing is remembered between calls: Windows
// proposes each rect from the pointer, so dragging further than
// [threshold] lets go again.
inline RECT SnapToEdges(RECT r, const EdgeInsets& in, const RECT* works,
                        size_t n, LONG threshold) {
  const LONG l = r.left + in.left, t = r.top + in.top;
  const LONG rt = r.right - in.right, b = r.bottom - in.bottom;
  LONG dx = 0, dy = 0;
  bool fx = false, fy = false;
  for (size_t i = 0; i < n; ++i) {
    const RECT& a = works[i];
    if (a.right <= a.left || a.bottom <= a.top) continue;
    if (t < a.bottom && b > a.top) {
      edge_snap::Consider(a.left - l, threshold, &dx, &fx);
      edge_snap::Consider(a.right - rt, threshold, &dx, &fx);
    }
    if (l < a.right && rt > a.left) {
      edge_snap::Consider(a.top - t, threshold, &dy, &fy);
      edge_snap::Consider(a.bottom - b, threshold, &dy, &fy);
    }
  }
  return RECT{r.left + dx, r.top + dy, r.right + dx, r.bottom + dy};
}

// Windows ends a move loop by keeping the window's top on the screen,
// which undoes a widget snapped to the top edge (its transparent margin
// above the screen). [last] is the rect the loop's last WM_MOVING left;
// [now] the window's rect after the loop. That rect again when [now] is
// it moved by at most [tol] px (the margin), nothing otherwise.
inline std::optional<RECT> SnappedPlaceAfterLoop(const RECT& now,
                                                 const RECT& last, LONG tol) {
  const LONG dx = now.left - last.left, dy = now.top - last.top;
  if (dx == 0 && dy == 0) return std::nullopt;
  if (now.right - now.left != last.right - last.left ||
      now.bottom - now.top != last.bottom - last.top) {
    return std::nullopt;
  }
  if (std::abs(dx) > tol || std::abs(dy) > tol) return std::nullopt;
  return last;
}

#endif  // RUNNER_EDGE_SNAP_H_
