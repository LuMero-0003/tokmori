#ifndef RUNNER_POPUP_NAV_H_
#define RUNNER_POPUP_NAV_H_

#include <vector>

// Keyboard movement in the popup menu, without a window (tested in
// windows/runner_tests): the next item that can be chosen from |from| in
// direction |dir| (+1 down, -1 up), wrapping around; from -1 it starts at
// the first (down) or last (up) item. -1 when no item can be chosen.
inline int NextSelectable(const std::vector<bool>& selectable, int from,
                          int dir) {
  const int n = static_cast<int>(selectable.size());
  int i = from;
  for (int step = 0; step < n; ++step) {
    i = i < 0 ? (dir > 0 ? 0 : n - 1) : (i + dir + n) % n;
    if (selectable[i]) return i;
  }
  return -1;
}

// Whether item |i| may be chosen (Enter, Space, a click).
inline bool CanChoose(const std::vector<bool>& selectable, int i) {
  return i >= 0 && i < static_cast<int>(selectable.size()) && selectable[i];
}

#endif  // RUNNER_POPUP_NAV_H_
