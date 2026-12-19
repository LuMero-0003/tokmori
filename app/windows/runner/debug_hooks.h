#ifndef RUNNER_DEBUG_HOOKS_H_
#define RUNNER_DEBUG_HOOKS_H_

#include <windows.h>

// Debug builds only (compiled out with NDEBUG): TOKMORI_DEBUG_SYNTHETIC_INPUT
// lets a live check drive the app with messages posted to its own windows
// while the real mouse is elsewhere. The Flutter view then ignores
// WM_MOUSELEAVE (the system sends it at once for a cursor outside the
// window, ending every posted hover), and the popup menu opens on the
// window (not at the real cursor) and stays open when it cannot take the
// activation (only the process with the last real input may).
inline bool SyntheticInputDebug() {
#ifdef NDEBUG
  return false;
#else
  static const bool on =
      ::GetEnvironmentVariableW(L"TOKMORI_DEBUG_SYNTHETIC_INPUT", nullptr,
                                0) > 0;
  return on;
#endif
}

#endif  // RUNNER_DEBUG_HOOKS_H_
