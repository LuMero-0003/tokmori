#ifndef RUNNER_POPUP_FIT_H_
#define RUNNER_POPUP_FIT_H_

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
