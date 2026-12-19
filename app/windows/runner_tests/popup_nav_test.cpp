// Tests of the popup menu's keyboard movement (runner/popup_nav.h).
#include <cstdio>

#include "popup_nav.h"

int PopupNavTests() {
  int failures = 0;
  auto check = [&](bool ok, const char* what) {
    if (!ok) {
      std::printf("FAIL popup_nav: %s\n", what);
      ++failures;
    }
  };
  // separator, item, disabled, item
  const std::vector<bool> menu{false, true, false, true};
  check(NextSelectable(menu, -1, 1) == 1, "down from none: first item");
  check(NextSelectable(menu, -1, -1) == 3, "up from none: last item");
  check(NextSelectable(menu, 1, 1) == 3, "skips disabled");
  check(NextSelectable(menu, 3, 1) == 1, "wraps around");
  check(NextSelectable(menu, 1, -1) == 3, "wraps up");
  // Nothing can be chosen: no hover, Enter does nothing.
  const std::vector<bool> none{false, false, false};
  check(NextSelectable(none, -1, 1) == -1, "all disabled: none (down)");
  check(NextSelectable(none, 1, -1) == -1, "all disabled: none (up)");
  check(!CanChoose(none, 2), "disabled cannot be chosen");
  check(!CanChoose(menu, -1), "no hover cannot be chosen");
  check(CanChoose(menu, 3), "an item can be chosen");
  check(NextSelectable({}, -1, 1) == -1, "empty menu");
  return failures;
}
