#ifndef RUNNER_WINDOW_STATE_H_
#define RUNNER_WINDOW_STATE_H_

#include <windows.h>

#include <optional>

// Where a window's WINDOWPLACEMENT coordinates start, in screen
// coordinates: the work area's top left for a normal top-level window
// (workspace coordinates), the screen's origin for one with
// WS_EX_TOOLWINDOW (screen coordinates; the widget has it). See
// WINDOWPLACEMENT on Microsoft Learn. [work] and [monitor] are the
// monitor's rects (MONITORINFO), [ex_style] the window's GWL_EXSTYLE.
inline POINT PlacementOrigin(LONG_PTR ex_style, const RECT& work,
                             const RECT& monitor) {
  if (ex_style & WS_EX_TOOLWINDOW) return POINT{0, 0};
  return POINT{work.left - monitor.left, work.top - monitor.top};
}

// The hidden window's placement once the widget's rect [window] is set,
// when the dashboard was left snapped (arranged: vertical, half or quarter
// screen) or maximized: its restore rect becomes [window] (in placement
// coordinates: see PlacementOrigin for [workspace_origin]), never
// maximized, still hidden. Windows keeps such a window arranged while it
// is hidden, so showing the widget (SW_SHOWNOACTIVATE, like SW_SHOWNORMAL)
// would restore the pre-snap dashboard rect over the widget's. Nothing to
// do for a normal window, whose restore rect follows it.
inline std::optional<WINDOWPLACEMENT> PlacementAt(const WINDOWPLACEMENT& now,
                                                  const RECT& window,
                                                  POINT workspace_origin,
                                                  bool arranged) {
  const bool maximized = now.showCmd == SW_SHOWMAXIMIZED ||
                         (now.flags & WPF_RESTORETOMAXIMIZED) != 0;
  if (!arranged && !maximized) return std::nullopt;
  WINDOWPLACEMENT p = now;
  p.length = sizeof(p);
  p.showCmd = SW_HIDE;
  p.flags &= ~static_cast<UINT>(WPF_RESTORETOMAXIMIZED);
  p.rcNormalPosition = window;
  ::OffsetRect(&p.rcNormalPosition, -workspace_origin.x, -workspace_origin.y);
  return p;
}

// Whether a window in the normal state is arranged (snapped): its rect is
// not its placement's normal rect. [normal] is in placement coordinates
// (see PlacementOrigin for [workspace_origin]). For when
// IsWindowArranged is not available.
inline bool LooksArranged(const RECT& window, const RECT& normal,
                          POINT workspace_origin, bool zoomed, bool iconic) {
  if (zoomed || iconic) return false;
  RECT screen = normal;
  ::OffsetRect(&screen, workspace_origin.x, workspace_origin.y);
  return !::EqualRect(&screen, &window);
}

#endif  // RUNNER_WINDOW_STATE_H_
