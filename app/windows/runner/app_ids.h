#ifndef RUNNER_APP_IDS_H_
#define RUNNER_APP_IDS_H_

#include <windows.h>

// Window class of the main window. Unique to this app so a second instance
// can find the first one with FindWindow.
constexpr wchar_t kMainWindowClassName[] = L"TOKMORI_MAIN_WINDOW";

// Per-session mutex that marks the running instance.
constexpr wchar_t kSingleInstanceMutexName[] =
    L"Local\\io.github.lumero.tokmori.instance";

// Posted by a second instance to the first: show the dashboard.
inline UINT ShowDashboardMessage() {
  static const UINT message =
      RegisterWindowMessageW(L"io.github.lumero.tokmori.show-dashboard");
  return message;
}

// Posted by the installer (and anyone else) to the running instance: quit
// through the app's own quit path, saving what is pending.
inline UINT QuitMessage() {
  static const UINT message =
      RegisterWindowMessageW(L"io.github.lumero.tokmori.quit");
  return message;
}

#endif  // RUNNER_APP_IDS_H_
