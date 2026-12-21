#ifndef RUNNER_WIDGET_HIT_H_
#define RUNNER_WIDGET_HIT_H_

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>

#include "edge_snap.h"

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

// A widget resize step (WM_SIZING) that sticks to the screens' edges: the
// proportional size first (AspectSized), then, when the dragged side's
// visible edge - the card, [k] of the window's width in from it - comes
// within [threshold] px of a work area's edge, the proportional size that
// puts the card's edge exactly there, the limit [max] applied again. Only
// the side that decides the size: the vertical one for a left, right or
// corner drag, the horizontal one for a top or bottom drag.
inline RECT SnapWidgetResize(RECT r, WPARAM edge, double aspect, SIZE max,
                             SIZE min, double k, const RECT* works, size_t n,
                             LONG threshold) {
  const RECT f = AspectSized(r, edge, aspect, max);
  const bool vertical = edge == WMSZ_TOP || edge == WMSZ_BOTTOM;
  const bool left = edge == WMSZ_LEFT || edge == WMSZ_TOPLEFT ||
                    edge == WMSZ_BOTTOMLEFT;
  const bool top = edge == WMSZ_TOP;
  const double inset = k * (f.right - f.left);
  const double l = f.left + inset, t = f.top + inset;
  const double rt = f.right - inset, b = f.bottom - inset;
  const double side = vertical ? (top ? t : b) : (left ? l : rt);
  bool found = false;
  double target = 0;
  for (size_t i = 0; i < n; ++i) {
    const RECT& a = works[i];
    if (a.right <= a.left || a.bottom <= a.top) continue;
    double edge_at;
    if (vertical) {
      if (!(l < a.right && rt > a.left)) continue;
      edge_at = top ? a.top : a.bottom;
    } else {
      if (!(t < a.bottom && b > a.top)) continue;
      edge_at = left ? a.left : a.right;
    }
    const double d = std::abs(edge_at - side);
    if (d <= threshold && (!found || d < std::abs(target - side))) {
      found = true;
      target = edge_at;
    }
  }
  if (!found) return f;
  RECT g = f;
  if (vertical) {
    // Card height = H - 2kW and W = H * aspect: the card's outer edge is
    // H (1 - k aspect) from the fixed one.
    const double per = 1 - k * aspect;
    if (per <= 0) return f;
    if (top) {
      g.top = f.bottom - static_cast<LONG>(std::lround((f.bottom - target) / per));
    } else {
      g.bottom = f.top + static_cast<LONG>(std::lround((target - f.top) / per));
    }
  } else {
    const double per = 1 - k;
    if (left) {
      g.left = f.right - static_cast<LONG>(std::lround((f.right - target) / per));
    } else {
      g.right = f.left + static_cast<LONG>(std::lround((target - f.left) / per));
    }
  }
  const RECT out = AspectSized(g, edge, aspect, max);
  // Only a size within the limits that still ends on the edge: otherwise
  // the proportional size alone (Windows keeps it within the limits).
  const LONG w = out.right - out.left, h = out.bottom - out.top;
  if (w < min.cx || h < min.cy) return f;
  const double oin = k * w;
  const double reached =
      vertical ? (top ? out.top + oin : out.bottom - oin)
               : (left ? out.left + oin : out.right - oin);
  if (std::abs(reached - target) > 1.5) return f;
  return out;
}

// The widget's rect for a new display scale (WM_DPICHANGED, on a scale
// change or a drag onto a monitor with another one): Windows' suggestion
// [s] (the size scaled by the change, each side rounded on its own), back
// in the widget's proportions ([aspect]) and never larger than [max]
// (WidgetMaxTrack on the monitor it lands on, which can be smaller than
// the scaled size). Its top left is kept.
inline RECT DpiChangedWidgetRect(RECT s, double aspect, SIZE max) {
  if (aspect <= 0) return s;
  return AspectSized(s, WMSZ_BOTTOMRIGHT, aspect, max);
}

// How much of the widget's card stays inside a work area while it is
// dragged or after the monitors change: a third of its width and half of
// its height. Either end (Mori or the reset time) plus part of the rings
// then stays in view, a target of 100+ logical px wide to grab again or
// right-click for the menu.
constexpr double kWidgetKeepWidth = 1.0 / 3;
constexpr double kWidgetKeepHeight = 1.0 / 2;

// The widget at [r] (screen px), its card [inset] px in from the window's
// sides, moved by as little as possible so that enough of the card
// ([kWidgetKeepWidth], [kWidgetKeepHeight]) lies inside one of the [n]
// work areas [works]. Unchanged when it already does in any of them, so
// it crosses freely from one monitor to the next.
inline RECT KeepWidgetReachable(RECT r, double inset, const RECT* works,
                                size_t n) {
  const double cl = r.left + inset, ct = r.top + inset;
  const double cr = r.right - inset, cb = r.bottom - inset;
  // The shift along one axis that brings [need] of [lo, hi] into
  // [a_lo, a_hi] (0 when it is there already).
  auto shift = [](double lo, double hi, LONG a_lo, LONG a_hi, double keep) {
    const double need = (std::min)(std::ceil((hi - lo) * keep),
                                   static_cast<double>(a_hi - a_lo));
    if (hi < a_lo + need) return a_lo + need - hi;
    if (lo > a_hi - need) return a_hi - need - lo;
    return 0.0;
  };
  bool found = false;
  double best_dx = 0, best_dy = 0, best = 0;
  for (size_t i = 0; i < n; ++i) {
    const RECT& a = works[i];
    if (a.right <= a.left || a.bottom <= a.top) continue;
    const double dx = shift(cl, cr, a.left, a.right, kWidgetKeepWidth);
    const double dy = shift(ct, cb, a.top, a.bottom, kWidgetKeepHeight);
    if (dx == 0 && dy == 0) return r;
    const double d = dx * dx + dy * dy;
    if (!found || d < best) {
      found = true;
      best = d;
      best_dx = dx;
      best_dy = dy;
    }
  }
  if (!found) return r;
  // Whole pixels, never short of the minimum.
  auto whole = [](double v) {
    return static_cast<LONG>(v > 0 ? std::ceil(v - 1e-9) : std::floor(v + 1e-9));
  };
  const LONG dx = whole(best_dx);
  const LONG dy = whole(best_dy);
  return RECT{r.left + dx, r.top + dy, r.right + dx, r.bottom + dy};
}

// The widget's window rect [r] after a display change or when shown: a
// card (the window less [inset] on each side) on none of the [n] work
// areas [works] comes back fully inside the nearest one, its size kept
// where it fits; one on a work area keeps the drag rule
// ([KeepWidgetReachable]).
inline RECT RecoverWidget(RECT r, double inset, const RECT* works, size_t n) {
  const LONG in = static_cast<LONG>(std::lround(inset));
  const RECT card{r.left + in, r.top + in, r.right - in, r.bottom - in};
  const RECT* nearest = nullptr;
  double best = 0;
  for (size_t i = 0; i < n; ++i) {
    const RECT& a = works[i];
    if (a.right <= a.left || a.bottom <= a.top) continue;
    if (card.left < a.right && card.right > a.left && card.top < a.bottom &&
        card.bottom > a.top) {
      return KeepWidgetReachable(r, inset, works, n);
    }
    const double cx = (card.left + card.right) / 2.0;
    const double cy = (card.top + card.bottom) / 2.0;
    const double dx = cx < a.left ? a.left - cx : (cx > a.right ? cx - a.right : 0);
    const double dy = cy < a.top ? a.top - cy : (cy > a.bottom ? cy - a.bottom : 0);
    const double d = dx * dx + dy * dy;
    if (!nearest || d < best) {
      nearest = &a;
      best = d;
    }
  }
  if (!nearest) return r;
  const RECT& a = *nearest;
  const LONG w = card.right - card.left, h = card.bottom - card.top;
  const LONG left =
      (std::max)(a.left, (std::min)(card.left, a.right - w));
  const LONG top = (std::max)(a.top, (std::min)(card.top, a.bottom - h));
  return RECT{left - in, top - in, left - in + (r.right - r.left),
              top - in + (r.bottom - r.top)};
}

#endif  // RUNNER_WIDGET_HIT_H_
