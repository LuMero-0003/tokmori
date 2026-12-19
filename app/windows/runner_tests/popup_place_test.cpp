// Tests of where the popup menu opens (runner/popup_place.h).
#include <cstdio>

#include "popup_place.h"

namespace {

// 1920x1080 monitor; the card is 200x300 inside a 12 px shadow margin.
constexpr int kShadow = 12;
constexpr int kW = 200 + kShadow * 2;
constexpr int kH = 300 + kShadow * 2;

RECT CardAt(POINT window) {
  return RECT{window.x + kShadow, window.y + kShadow, window.x + kShadow + 200,
              window.y + kShadow + 300};
}

bool Inside(const RECT& card, const RECT& work) {
  return card.left >= work.left && card.top >= work.top &&
         card.right <= work.right && card.bottom <= work.bottom;
}

}  // namespace

int PopupPlaceTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL popup_place: %s\n", what);
      ++failures;
    }
  };
  auto tray = [](POINT at, RECT work) {
    return CardAt(PlacePopup(at, kW, kH, kShadow, work, PopupAnchor::kTray));
  };

  // Taskbar at the bottom (48 px): the icon is below the work area.
  {
    const RECT work{0, 0, 1920, 1032};
    const RECT c = tray({1800, 1056}, work);
    check(Inside(c, work), "bottom: inside the work area");
    check(c.bottom == 1032, "bottom: sits on the taskbar");
    check(c.right == 1800, "bottom: opens to the left of a right-hand icon");
    const RECT l = tray({100, 1056}, work);
    check(l.left == 100 && Inside(l, work), "bottom: opens right near the left");
  }
  // Taskbar at the top.
  {
    const RECT work{0, 48, 1920, 1080};
    const RECT c = tray({1800, 20}, work);
    check(Inside(c, work), "top: inside");
    check(c.top == 48, "top: hangs under the taskbar");
  }
  // Taskbar on the left.
  {
    const RECT work{64, 0, 1920, 1080};
    const RECT c = tray({30, 1000}, work);
    check(Inside(c, work), "left: inside");
    check(c.left == 64, "left: next to the taskbar");
    check(c.bottom == 1000, "left: opens upwards near the bottom");
  }
  // Taskbar on the right.
  {
    const RECT work{0, 0, 1856, 1080};
    const RECT c = tray({1890, 1000}, work);
    check(Inside(c, work), "right: inside");
    check(c.right == 1856, "right: next to the taskbar");
  }
  // Overflow flyout: the pointer is inside the work area, above the bar.
  {
    const RECT work{0, 0, 1920, 1032};
    const RECT c = tray({1700, 980}, work);
    check(Inside(c, work), "flyout: inside");
    check(c.bottom == 980 && c.right == 1700, "flyout: up and to the left");
  }
  // A second monitor left of the primary, negative coordinates, at 150%.
  {
    const RECT work{-2560, 0, 0, 1368};
    const RECT c = tray({-40, 1400}, work);
    check(Inside(c, work), "second monitor: inside");
  }
  // A work area smaller than the card: the top-left corner stays in.
  {
    const RECT work{0, 0, 150, 200};
    const RECT c = tray({140, 190}, work);
    check(c.left == 0 && c.top == 0, "tiny work area: top-left kept");
  }
  // The widget menu keeps its rule: below-right, flipped at the edges.
  {
    const RECT work{0, 0, 1920, 1032};
    const RECT c = CardAt(
        PlacePopup({500, 400}, kW, kH, kShadow, work, PopupAnchor::kPointer));
    check(c.left == 500 && c.top == 400, "pointer: below and right");
    const RECT f = CardAt(PlacePopup({1900, 1000}, kW, kH, kShadow, work,
                                     PopupAnchor::kPointer));
    check(f.right == 1900 && f.bottom == 1000, "pointer: flipped at edges");
  }
  return failures;
}
