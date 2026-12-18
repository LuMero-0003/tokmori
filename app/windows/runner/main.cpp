#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "app_ids.h"
#include "flutter_window.h"
#include "utils.h"

namespace {

// Asks the already running instance to show its dashboard. Its window may
// not exist yet when both start at once, so this retries for a while.
void ActivateRunningInstance() {
  for (int i = 0; i < 50; ++i) {
    HWND other = ::FindWindowW(kMainWindowClassName, nullptr);
    if (other) {
      DWORD pid = 0;
      ::GetWindowThreadProcessId(other, &pid);
      // Lets the other process bring its window to the front.
      ::AllowSetForegroundWindow(pid);
      ::PostMessageW(other, ShowDashboardMessage(), 0, 0);
      return;
    }
    ::Sleep(100);
  }
}

bool HasArgument(const std::vector<std::string>& args, const char* name) {
  for (const auto& a : args) {
    if (a == name) return true;
  }
  return false;
}

// Whether this launch came from the Windows startup entry.
bool IsAutostartLaunch(const std::vector<std::string>& args) {
  return HasArgument(args, "--autostart");
}

// Whether the self-update script started this process (updater.dart,
// afterUpdateArg). The version it replaces or restarts has exited, but its
// mutex may be released a moment later than its exe file.
bool IsAfterUpdateLaunch(const std::vector<std::string>& args) {
  return HasArgument(args, "--after-update");
}

// How long a launch by the update script waits for the previous instance
// to release the single-instance mutex.
constexpr DWORD kAfterUpdateMutexWaitMs = 30000;

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // One instance per user session. The mutex is released when the process
  // exits, which the self-update script waits for before restarting.
  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  HANDLE instance_mutex =
      ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutexName);
  bool already_running =
      instance_mutex && ::GetLastError() == ERROR_ALREADY_EXISTS;
  if (already_running && IsAfterUpdateLaunch(command_line_arguments)) {
    // Owning the mutex once the previous instance is gone (an abandoned
    // mutex is owned as well) makes this the instance.
    DWORD waited =
        ::WaitForSingleObject(instance_mutex, kAfterUpdateMutexWaitMs);
    already_running = waited != WAIT_OBJECT_0 && waited != WAIT_ABANDONED;
  }
  if (already_running) {
    // A late sign-in launch while the user already runs the app leaves it
    // exactly as it is; only a manual launch brings up the dashboard.
    if (!IsAutostartLaunch(command_line_arguments)) ActivateRunningInstance();
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(900, 560);
  if (!window.Create(L"\uD1A0\uD070\uBAA8\uB9AC", origin, size)) {
    return EXIT_FAILURE;
  }
  // The window is only destroyed once Dart asked to quit (see FlutterWindow),
  // and destroying it ends the message loop.
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (instance_mutex) {
    ::ReleaseMutex(instance_mutex);
    ::CloseHandle(instance_mutex);
  }
  return EXIT_SUCCESS;
}
