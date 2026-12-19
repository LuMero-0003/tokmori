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

#endif  // RUNNER_WIDGET_HIT_H_
