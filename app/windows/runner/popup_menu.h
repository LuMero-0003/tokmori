#ifndef RUNNER_POPUP_MENU_H_
#define RUNNER_POPUP_MENU_H_

#include <windows.h>

#include <functional>
#include <string>
#include <vector>

#include "popup_place.h"

// |done| gets this when the menu could not be shown (Windows refused it
// the foreground, so it could never be dismissed).
constexpr int kPopupNotShown = -2;

// The widget's right-click menu: a small top-level layered window drawn
// with GDI+ (rounded card, shadow, icons, hover, check marks, separators).
// It is its own window, so it is never clipped by the 320x120 widget, sits
// above other windows whatever the widget's pin is, and needs no change to
// the widget window (no resize, no flash).
struct PopupMenuItem {
  int id = 0;
  std::wstring label;
  // Segoe Fluent Icons / Segoe MDL2 Assets code point; 0 for none.
  wchar_t icon = 0;
  bool checked = false;
  bool separator = false;
  // Shown muted; never hovered or chosen.
  bool disabled = false;
  // Text that is not an action (never hovered or chosen): 1 = a title line
  // (bold), 2 = a detail line (smaller, muted). 0 for an item.
  int header = 0;
};

struct PopupMenuTheme {
  // 0xAARRGGBB.
  unsigned int background = 0xFFFFFFFF;
  unsigned int text = 0xFF4A3728;
  unsigned int muted = 0xFF776353;
  unsigned int hover = 0x29F2994A;
  unsigned int accent = 0xFFF2994A;
  unsigned int border = 0xFFEADFD3;
  unsigned int shadow = 0x1A8C5A2B;
};

// Opens the menu at |screen_point| (physical pixels; placed as |anchor|
// says, see PlacePopup) and calls |done| once with the chosen item's id,
// -1 when it was dismissed (Esc, a click elsewhere, focus lost) or
// kPopupNotShown. Only one menu is open at a time; opening a new one
// dismisses the old one first.
void ShowPopupMenu(HWND owner, POINT screen_point,
                   std::vector<PopupMenuItem> items, PopupMenuTheme theme,
                   bool animate, PopupAnchor anchor,
                   std::function<void(int)> done);

// Closes an open menu as dismissed (e.g. on quit).
void ClosePopupMenu();

#endif  // RUNNER_POPUP_MENU_H_
