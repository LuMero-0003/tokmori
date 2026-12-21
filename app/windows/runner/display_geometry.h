#ifndef RUNNER_DISPLAY_GEOMETRY_H_
#define RUNNER_DISPLAY_GEOMETRY_H_

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <vector>

#include "edge_snap.h"

// One monitor as enumerated now (EnumDisplayMonitors): its rect and work
// area in physical screen px, its DPI, whether it is the primary one.
struct MonitorShot {
  RECT monitor{};
  RECT work{};
  UINT dpi = 96;
  bool primary = false;
};

namespace display_geometry {

inline bool SameRect(const RECT& a, const RECT& b) {
  return a.left == b.left && a.top == b.top && a.right == b.right &&
         a.bottom == b.bottom;
}

inline bool Before(const MonitorShot& a, const MonitorShot& b) {
  if (a.monitor.left != b.monitor.left) return a.monitor.left < b.monitor.left;
  return a.monitor.top < b.monitor.top;
}

}  // namespace display_geometry

// The monitors sorted by their physical top left (the order Dart keys
// layouts by), so enumeration order never matters.
inline std::vector<MonitorShot> SortedMonitors(std::vector<MonitorShot> m) {
  std::sort(m.begin(), m.end(), display_geometry::Before);
  return m;
}

// Whether two snapshots describe the same displays: the same monitors,
// work areas, DPIs and primary, in any order. A window merely moved onto
// a monitor of another scale changes nothing here; a monitor turned off,
// a new resolution, scale or taskbar does.
inline bool SameMonitors(const std::vector<MonitorShot>& a,
                         const std::vector<MonitorShot>& b) {
  if (a.size() != b.size()) return false;
  const auto sa = SortedMonitors(a), sb = SortedMonitors(b);
  for (size_t i = 0; i < sa.size(); ++i) {
    const MonitorShot &x = sa[i], &y = sb[i];
    if (!display_geometry::SameRect(x.monitor, y.monitor) ||
        !display_geometry::SameRect(x.work, y.work) || x.dpi != y.dpi ||
        x.primary != y.primary) {
      return false;
    }
  }
  return true;
}

// Whether a snapshot can be placed against: at least one monitor, and
// every monitor and work area with a size (none while Windows is still
// reconfiguring, e.g. on an RDP reconnect).
inline bool UsableMonitors(const std::vector<MonitorShot>& m) {
  if (m.empty()) return false;
  for (const auto& s : m) {
    if (s.monitor.right <= s.monitor.left ||
        s.monitor.bottom <= s.monitor.top || s.work.right <= s.work.left ||
        s.work.bottom <= s.work.top || s.dpi == 0) {
      return false;
    }
  }
  return true;
}

// Whether [a] and [b] are the same rect give or take [tol] px per side.
inline bool NearlySame(const RECT& a, const RECT& b, LONG tol) {
  return std::abs(a.left - b.left) <= tol && std::abs(a.top - b.top) <= tol &&
         std::abs(a.right - b.right) <= tol &&
         std::abs(a.bottom - b.bottom) <= tol;
}

// Whether [v] lies fully within one current work area (give or take
// [tol] px): a placement target still on the desktop as it is now.
inline bool OnAWorkArea(const RECT& v, const std::vector<MonitorShot>& m,
                        LONG tol) {
  for (const auto& s : m) {
    if (v.left >= s.work.left - tol && v.top >= s.work.top - tol &&
        v.right <= s.work.right + tol && v.bottom <= s.work.bottom + tol) {
      return true;
    }
  }
  return false;
}

// Whether [v] overlaps any current work area.
inline bool TouchesAWorkArea(const RECT& v, const std::vector<MonitorShot>& m) {
  for (const auto& s : m) {
    if (v.left < s.work.right && v.right > s.work.left &&
        v.top < s.work.bottom && v.bottom > s.work.top) {
      return true;
    }
  }
  return false;
}

// [r] moved fully inside [work], shrunk to it when larger.
inline RECT FitInside(const RECT& r, const RECT& work) {
  const LONG w = (std::min)(r.right - r.left, work.right - work.left);
  const LONG h = (std::min)(r.bottom - r.top, work.bottom - work.top);
  const LONG left = (std::max)(work.left, (std::min)(r.left, work.right - w));
  const LONG top = (std::max)(work.top, (std::min)(r.top, work.bottom - h));
  return RECT{left, top, left + w, top + h};
}

// Whether an enumeration is a whole snapshot: EnumDisplayMonitors
// succeeded ([enumerated_ok]) and every one of the [enumerated] monitors
// it reported was read into [shots].
inline bool CompleteSnapshot(BOOL enumerated_ok, size_t enumerated,
                             const std::vector<MonitorShot>& shots) {
  return enumerated_ok && shots.size() == enumerated;
}

// The minimum tracking size [min] (frame included), never larger than the
// work area it is placed in ([work_w] x [work_h]): Windows enlarges a
// framed window to its minimum on every placement, so a dashboard fitted
// to a small work area would otherwise overflow it.
inline SIZE CappedMinTrack(SIZE min, LONG work_w, LONG work_h) {
  return SIZE{(std::min)(min.cx, (std::max)(work_w, 1L)),
              (std::min)(min.cy, (std::max)(work_h, 1L))};
}

// The widget's insets for a card [visible_w] px wide, its card inset
// being [k] of the window's width on every side.
inline EdgeInsets WidgetInsetsForVisible(LONG visible_w, double k) {
  if (k <= 0 || k >= 0.5) return EdgeInsets{};
  const double window_w = visible_w / (1 - 2 * k);
  const LONG inset = static_cast<LONG>(std::lround(window_w * k));
  return EdgeInsets{inset, inset, inset, inset};
}

// Insets measured at [from_dpi], as they are at [to_dpi] (the dashboard's
// invisible borders scale with the monitor).
inline EdgeInsets ScaledInsets(const EdgeInsets& in, UINT from_dpi,
                               UINT to_dpi) {
  if (from_dpi == 0 || from_dpi == to_dpi) return in;
  const double k = static_cast<double>(to_dpi) / from_dpi;
  auto s = [k](LONG v) { return static_cast<LONG>(std::lround(v * k)); };
  return EdgeInsets{s(in.left), s(in.top), s(in.right), s(in.bottom)};
}

// The window rect whose visible part is [visible].
inline RECT WindowForVisible(const RECT& visible, const EdgeInsets& in) {
  return RECT{visible.left - in.left, visible.top - in.top,
              visible.right + in.right, visible.bottom + in.bottom};
}

#endif  // RUNNER_DISPLAY_GEOMETRY_H_
