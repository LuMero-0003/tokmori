#ifndef RUNNER_POPUP_PLACE_H_
#define RUNNER_POPUP_PLACE_H_

#include <windows.h>

#include <algorithm>
#include <optional>

// Where the popup menu's window goes (tested in windows/runner_tests).
// |at| is the pointer, |width| x |height| the whole layered window, which
// has a |shadow| margin on every side around the card; |work| is the work
// area of the pointer's monitor (all in physical pixels). The card, not the
// shadow, is kept inside |work|.
//
// kPointer (the widget menu): the card opens below and to the right of the
// pointer, flipped when that would leave the work area.
//
// kTray (the tray icon's menu): the card opens away from the screen edge
// the pointer is near, so on a taskbar at the bottom it opens upwards, at
// the top downwards, on the left to the right and on the right to the
// left; in the overflow flyout (inside the work area) the same rule picks
// the side with room. It keeps the shadow's width from the pointer. Then
// it is pushed fully into the work area, so it never covers the taskbar
// and never leaves the screen.
enum class PopupAnchor { kPointer, kTray };

inline POINT PlacePopup(POINT at, int width, int height, int shadow,
                        RECT work, PopupAnchor anchor) {
  const int card_w = width - shadow * 2;
  const int card_h = height - shadow * 2;
  int left;  // card
  int top;
  if (anchor == PopupAnchor::kTray) {
    const bool open_left = at.x > (work.left + work.right) / 2;
    const bool open_up = at.y > (work.top + work.bottom) / 2;
    // The shadow's width away from the pointer: the window (shadow
    // included) never covers it, so a second click on the icon reaches
    // the icon instead of the menu's shadow.
    left = open_left ? at.x - card_w - shadow : at.x + shadow;
    top = open_up ? at.y - card_h - shadow : at.y + shadow;
  } else {
    left = at.x;
    top = at.y;
    if (left + card_w > work.right) left = at.x - card_w;
    if (top + card_h > work.bottom) top = at.y - card_h;
  }
  // Into the work area; a card larger than it keeps its top-left corner in.
  left = (std::max)(static_cast<int>(work.left),
                  (std::min)(left, static_cast<int>(work.right) - card_w));
  top = (std::max)(static_cast<int>(work.top),
                 (std::min)(top, static_cast<int>(work.bottom) - card_h));
  return POINT{left - shadow, top - shadow};
}

// Where the tray menu is anchored: the pointer while it is on the tray
// icon (a right click), otherwise the icon's centre (opened from the
// keyboard, or the pointer moved away before the menu opened); the
// pointer when the icon's rectangle is unknown.
inline POINT TrayAnchorPoint(const std::optional<RECT>& icon, POINT cursor) {
  if (!icon) return cursor;
  if (::PtInRect(&*icon, cursor)) return cursor;
  return POINT{(icon->left + icon->right) / 2, (icon->top + icon->bottom) / 2};
}

#endif  // RUNNER_POPUP_PLACE_H_
