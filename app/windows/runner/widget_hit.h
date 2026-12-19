#ifndef RUNNER_WIDGET_HIT_H_
#define RUNNER_WIDGET_HIT_H_

#include <windows.h>

#include <algorithm>
#include <cmath>

// The widget's visible card in window pixels: inset from the window edge,
// corner radius, and the resize band around its outline (inside, outside).
struct WidgetShape {
  double inset = 0;
  double radius = 0;
  double band_in = 0;
  double band_out = 0;
};

// Band around the card's outline that resizes, in logical px.
constexpr double kWidgetBandIn = 6.0;
constexpr double kWidgetBandOut = 4.0;

// The card of a widget [width] px wide: laid out [design_width] wide with
// the card [design_inset] from the edge and [design_radius] round, then
// scaled to the window (the aspect ratio is kept). The band follows the
// display scale [dpr].
inline WidgetShape WidgetShapeFor(LONG width, double dpr, double design_width,
                                  double design_inset, double design_radius) {
  const double k = design_width > 0 ? width / design_width : 1.0;
  return WidgetShape{design_inset * k, design_radius * k, kWidgetBandIn * dpr,
                     kWidgetBandOut * dpr};
}

// The resize code at [p] (client px) of a [w]x[h] widget with [shape]:
// within the band around the card's rounded outline, the edge codes along
// the straight sides and the corner codes along the arcs; HTCLIENT
// elsewhere (inside: content and dragging; outside the card beyond the
// band: the transparent corners, never a resize zone).
inline LRESULT WidgetHit(POINT p, LONG w, LONG h, const WidgetShape& shape) {
  const double left = shape.inset, top = shape.inset;
  const double right = w - shape.inset, bottom = h - shape.inset;
  if (right <= left || bottom <= top) return HTCLIENT;
  const double r =
      std::clamp(shape.radius, 0.0, (std::min)(right - left, bottom - top) / 2);
  // Pixel centre.
  const double x = p.x + 0.5, y = p.y + 0.5;
  // Signed distance to the rounded rectangle's outline (negative inside).
  const double cx = (left + right) / 2, cy = (top + bottom) / 2;
  const double qx = std::abs(x - cx) - ((right - left) / 2 - r);
  const double qy = std::abs(y - cy) - ((bottom - top) / 2 - r);
  const double outside =
      std::hypot((std::max)(qx, 0.0), (std::max)(qy, 0.0));
  const double d = outside + (std::min)((std::max)(qx, qy), 0.0) - r;
  if (d < -shape.band_in || d > shape.band_out) return HTCLIENT;
  const bool west = x < cx, north = y < cy;
  if (qx > 0 && qy > 0) {
    // Along an arc.
    if (north) return west ? HTTOPLEFT : HTTOPRIGHT;
    return west ? HTBOTTOMLEFT : HTBOTTOMRIGHT;
  }
  // Along a straight side: the nearer one.
  if (qx >= qy) return west ? HTLEFT : HTRIGHT;
  return north ? HTTOP : HTBOTTOM;
}

// The largest size a drag may give the widget, in physical pixels: its
// limit ([max_w] x [max_h]) but never larger than the monitor's work area
// ([work_w] x [work_h]), in the widget's proportions ([aspect] = w / h;
// 0 limits each side on its own).
inline SIZE WidgetMaxTrack(LONG max_w, LONG max_h, LONG work_w, LONG work_h,
                           double aspect) {
  if (aspect <= 0) {
    return SIZE{(std::min)(max_w, work_w), (std::min)(max_h, work_h)};
  }
  double w = static_cast<double>((std::min)(max_w, work_w));
  double h = w / aspect;
  if (h > work_h) {
    h = work_h;
    w = h * aspect;
  }
  return SIZE{static_cast<LONG>(std::lround(w)),
              static_cast<LONG>(std::lround(h))};
}

// A widget resize step (WM_SIZING): [r] as dragged by [edge] (WMSZ_*),
// with the widget's proportions ([aspect] = w / h). A side or vertical
// drag decides from the dragged side, a corner from the width. Then
// never larger than [max] (WidgetMaxTrack): the size that follows from
// the other side can round 1 px past it. The side or corner opposite the
// dragged one stays put.
inline RECT AspectSized(RECT r, WPARAM edge, double aspect, SIZE max) {
  double w = r.right - r.left;
  double h = r.bottom - r.top;
  if (edge == WMSZ_TOP || edge == WMSZ_BOTTOM) {
    w = std::lround(h * aspect);
  } else {
    h = std::lround(w / aspect);
  }
  LONG cw = static_cast<LONG>(w), ch = static_cast<LONG>(h);
  if (cw > max.cx || ch > max.cy) {
    cw = (std::min)(cw, max.cx);
    ch = static_cast<LONG>(std::lround(cw / aspect));
    if (ch > max.cy) {
      ch = max.cy;
      cw = (std::min)(max.cx, static_cast<LONG>(std::floor(ch * aspect)));
    }
  }
  const bool left = edge == WMSZ_LEFT || edge == WMSZ_TOPLEFT ||
                    edge == WMSZ_BOTTOMLEFT;
  const bool top = edge == WMSZ_TOP || edge == WMSZ_TOPLEFT ||
                   edge == WMSZ_TOPRIGHT;
  if (left) {
    r.left = r.right - cw;
  } else {
    r.right = r.left + cw;
  }
  if (top) {
    r.top = r.bottom - ch;
  } else {
    r.bottom = r.top + ch;
  }
  return r;
}

#endif  // RUNNER_WIDGET_HIT_H_
