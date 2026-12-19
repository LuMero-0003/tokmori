// Tests of where the popup menu opens (runner/popup_place.h).
#include <cstdio>

#include "popup_fit.h"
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
    check(c.right == 1800 - kShadow,
          "bottom: opens to the left of a right-hand icon");
    const RECT l = tray({100, 1056}, work);
    check(l.left == 100 + kShadow && Inside(l, work),
          "bottom: opens right near the left");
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
    check(c.bottom == 1000 - kShadow, "left: opens upwards near the bottom");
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
    check(c.bottom == 980 - kShadow && c.right == 1700 - kShadow,
          "flyout: up and to the left");
  }
  // A second monitor left of the primary, negative coordinates, at 150%:
  // the card and its shadow at that scale.
  {
    const RECT work{-2560, 0, 0, 1368};
    const int sh = kShadow * 3 / 2;
    const POINT w = PlacePopup({-40, 1400}, 300 + sh * 2, 450 + sh * 2, sh,
                               work, PopupAnchor::kTray);
    const RECT c{w.x + sh, w.y + sh, w.x + sh + 300, w.y + sh + 450};
    check(Inside(c, work), "second monitor 150%: inside");
    check(c.bottom == 1368 && c.right == -40 - sh,
          "second monitor 150%: up-left");
  }
  // The pointer is never under the menu's window, shadow included: a
  // second right-click on the icon reaches the icon (review 2 M-4).
  {
    struct Case { POINT at; RECT work; };
    for (const Case& k : {Case{{1800, 1056}, {0, 0, 1920, 1032}},
                          Case{{1800, 20}, {0, 48, 1920, 1080}},
                          Case{{30, 1000}, {64, 0, 1920, 1080}},
                          Case{{1890, 1000}, {0, 0, 1856, 1080}},
                          Case{{1700, 980}, {0, 0, 1920, 1032}}}) {
      const POINT w = PlacePopup(k.at, kW, kH, kShadow, k.work,
                                 PopupAnchor::kTray);
      const RECT window{w.x, w.y, w.x + kW, w.y + kH};
      check(!::PtInRect(&window, k.at), "tray: pointer outside the window");
    }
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
  // The tray icon's rectangle, not the pointer, when the pointer is not
  // on the icon (keyboard, or moved away before the menu opened).
  {
    const RECT icon{1800, 1040, 1832, 1072};
    const POINT on = TrayAnchorPoint(icon, {1810, 1050});
    check(on.x == 1810 && on.y == 1050, "anchor: the pointer on the icon");
    const POINT away = TrayAnchorPoint(icon, {300, 200});
    check(away.x == 1816 && away.y == 1056, "anchor: icon centre otherwise");
    const POINT none = TrayAnchorPoint(std::nullopt, {300, 200});
    check(none.x == 300 && none.y == 200, "anchor: pointer without an icon");
  }
  return failures;
}

// Which rows of the tray menu fit the work area (runner/popup_fit.h).
int PopupFitTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL popup_fit: %s\n", what);
      ++failures;
    }
  };
  // The widget-mode tray menu with every provider, statistics and an
  // update (review 2 I-5): title, 5 usage lines, 12 commands, 5 dividers.
  std::vector<PopupMenuItem> items;
  auto add = [&](int header, bool separator = false) {
    PopupMenuItem it;
    it.header = header;
    it.separator = separator;
    items.push_back(it);
  };
  add(1);
  for (int i = 0; i < 5; ++i) add(2);
  for (int i = 0; i < 12; ++i) add(0);
  for (int i = 0; i < 5; ++i) add(0, true);
  // The card inside its shadow margin: whole pixels, one rule for
  // drawing, placing and hit testing (12.5 px at 125 % is 13 everywhere).
  {
    const struct { double scale; int margin; } cases[] = {
        {1.0, 10}, {1.25, 13}, {1.5, 15}, {1.75, 18}, {2.0, 20}};
    for (const auto& c : cases) {
      check(PopupShadowMargin(c.scale) == c.margin, "shadow margin");
      const RECT r = PopupCardRect(300, 500, c.scale);
      check(r.left == c.margin && r.top == c.margin &&
                r.right == 300 - c.margin && r.bottom == 500 - c.margin,
            "card rect inside the margin");
    }
  }
  // Hairlines: whole physical pixels, never thinner than one, never
  // thicker than one logical pixel.
  check(PopupHairline(1.0) == 1.0f, "hairline at 100%");
  check(PopupHairline(1.25) == 1.0f, "hairline at 125%");
  check(PopupHairline(1.5) == 1.0f, "hairline at 150%");
  check(PopupHairline(1.75) == 1.0f, "hairline at 175%");
  check(PopupHairline(3.0) == 3.0f, "hairline at 300%");
  check(PopupHairline(2.0) == 2.0f, "hairline at 200%");
  check(PopupHairline(0.5) == 1.0f, "hairline below 100%");
  // A line of width w centred on y covers whole rows: rows [3, 4) for 1,
  // [3, 5) for 2 from a centre anywhere in row 3.
  check(PopupHairlineCentre(3.7f, 1.0f) == 3.5f, "1 px line centre");
  check(PopupHairlineCentre(3.2f, 2.0f) == 4.0f, "2 px line centre");

  // About 0.8 of the earlier 605 / 908.
  check(PopupCardHeight(items, 1.0) == 483, "card height at 100%");
  check(PopupCardHeight(items, 1.5) == 725, "card height at 150%");

  // 1920x1080 at 100% (48 px taskbar): everything.
  {
    const auto fit = FitPopupItems(items, 1.0, 1032);
    check(fit && fit->size() == items.size(), "1080p 100%: all rows");
  }
  // Too tall with the usage lines, fits without them.
  {
    const auto fit = FitPopupItems(items, 1.0, 450);
    bool details = false;
    if (fit) {
      for (const auto& it : *fit) details = details || it.header == 2;
    }
    check(fit && fit->size() == items.size() - 5 && !details,
          "short work area: usage lines dropped, every command kept");
    check(fit && PopupCardHeight(*fit, 1.0) <= 450, "short: it fits");
  }
  // 1366x768 at 150% (72 px taskbar): the commands fit.
  {
    const auto fit = FitPopupItems(items, 1.5, 768 - 72);
    check(fit && fit->size() == items.size() - 5,
          "1366x768 150%: the commands fit");
  }
  // Not even the commands fit: no popup (the caller shows the system
  // menu, which Windows scrolls).
  {
    const auto fit = FitPopupItems(items, 1.5, 500);
    check(!fit, "500 px at 150%: does not fit at all");
  }
  return failures;
}
