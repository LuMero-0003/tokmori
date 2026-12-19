#ifndef RUNNER_POPUP_FIT_H_
#define RUNNER_POPUP_FIT_H_

#include <algorithm>
#include <cmath>
#include <optional>
#include <vector>

#include "popup_menu.h"

// Row sizes of the popup menu in logical pixels (scaled by the monitor's
// DPI), shared by its layout (popup_menu.cpp) and the fit check below.
// About 0.8 of the first design (6, 34, 9, 30, 22).
constexpr float kPopupPad = 5.0f;  // card padding, top and bottom
constexpr float kPopupItemH = 27.0f;
constexpr float kPopupSepH = 7.0f;
constexpr float kPopupTitleH = 24.0f;
constexpr float kPopupDetailH = 18.0f;

// Room around the card for its shadow (logical px).
constexpr float kPopupShadow = 10.0f;

// That room in physical pixels at |scale|: whole pixels, the one value
// for drawing, placing and hit testing the card.
inline int PopupShadowMargin(double scale) {
  return static_cast<int>(std::lround(kPopupShadow * scale));
}

// The card in a popup window |width| x |height| physical px.
inline RECT PopupCardRect(int width, int height, double scale) {
  const int m = PopupShadowMargin(scale);
  return RECT{m, m, width - m, height - m};
}

// The width of a 1 px (logical) line at |scale|: whole physical pixels, so
// it stays sharp; never thinner than one, never thicker than 1 logical px.
inline float PopupHairline(double scale) {
  return static_cast<float>((std::max)(1.0, std::floor(scale + 1e-9)));
}

// Where to centre a line |width| physical px wide that should sit in the
// pixel row containing |y|, so it covers whole rows (with GDI+'s
// PixelOffsetModeHalf, row r spans [r, r + 1)).
inline float PopupHairlineCentre(float y, float width) {
  return std::floor(y) + width / 2;
}

inline float PopupRowHeight(const PopupMenuItem& it) {
  return it.separator     ? kPopupSepH
         : it.header == 1 ? kPopupTitleH
         : it.header == 2 ? kPopupDetailH
                          : kPopupItemH;
}

// The card's height (without the shadow) in physical pixels at |scale|.
inline int PopupCardHeight(const std::vector<PopupMenuItem>& items,
                           double scale) {
  float h = kPopupPad * 2;
  for (const auto& it : items) h += PopupRowHeight(it);
  return static_cast<int>(std::ceil(h * scale));
}

// The rows to show in a work area |work_height| physical pixels tall: all
// of them; or, when they do not fit, all but the detail lines (the usage
// summary, also in the tooltip), so every command stays reachable; or
// nothing when even that does not fit. Then the caller shows the plain
// system menu instead, which Windows scrolls.
inline std::optional<std::vector<PopupMenuItem>> FitPopupItems(
    const std::vector<PopupMenuItem>& items, double scale, int work_height) {
  if (PopupCardHeight(items, scale) <= work_height) return items;
  std::vector<PopupMenuItem> compact;
  for (const auto& it : items) {
    if (it.header != 2) compact.push_back(it);
  }
  if (PopupCardHeight(compact, scale) <= work_height) return compact;
  return std::nullopt;
}

#endif  // RUNNER_POPUP_FIT_H_
