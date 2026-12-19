#ifndef RUNNER_DEBUG_HOOKS_H_
#define RUNNER_DEBUG_HOOKS_H_

#include <windows.h>

#include <string>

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

// Debug builds only: TOKMORI_DEBUG_POPUP_FAIL=render|timer|tall makes the
// popup menu fail that way (its first drawing fails; its fade timer cannot
// be set; the work area is treated as too short for it), so a live check
// can see the fallback paths. False for any other |what| and in release.
inline bool PopupFailDebug(const wchar_t* what) {
#ifdef NDEBUG
  (void)what;
  return false;
#else
  wchar_t value[16] = {};
  const DWORD n = ::GetEnvironmentVariableW(L"TOKMORI_DEBUG_POPUP_FAIL", value,
                                            16);
  return n > 0 && n < 16 && std::wstring(value) == what;
#endif
}

#endif  // RUNNER_DEBUG_HOOKS_H_
