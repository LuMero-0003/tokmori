#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Lets the window close for real: WM_CLOSE is no longer turned into a
  // "closeRequested" call to Dart.
  void AllowCloseAndClose();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // "tokmori/window": Dart <-> runner window control (close, quit, show).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  // Set once Dart asked to quit (or Windows is ending the session).
  bool close_allowed_ = false;

  // Last "animation effects off" value reported to Dart.
  bool reduce_motion_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
