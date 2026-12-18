#include "flutter_window.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <optional>

#include "app_ids.h"
#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "tokmori/window",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "quit") {
          result->Success();
          AllowCloseAndClose();
        } else if (call.method_name() == "hwnd") {
          result->Success(flutter::EncodableValue(
              static_cast<int64_t>(reinterpret_cast<intptr_t>(GetHandle()))));
        } else {
          result->NotImplemented();
        }
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::AllowCloseAndClose() {
  close_allowed_ = true;
  // Posted, so the Dart call that asked for it returns first.
  ::PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
}

void FlutterWindow::OnDestroy() {
  channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Closing the window (title bar X, Alt+F4, taskbar, WM_CLOSE from another
  // program) never ends the app: Dart switches to widget mode instead. Only
  // an explicit quit from Dart (tray or widget menu) lets WM_CLOSE through.
  // Plugins may veto WM_SYSCOMMAND/SC_CLOSE earlier, but a raw WM_CLOSE
  // reaches this point and would otherwise destroy the window.
  if (message == WM_CLOSE && !close_allowed_) {
    if (!channel_) {
      return 0;
    }
    channel_->InvokeMethod(
        "closeRequested", nullptr,
        std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
            nullptr, nullptr, [this]() {
              // Dart has no handler (not started or failed early): behave
              // like a normal window rather than becoming unclosable.
              AllowCloseAndClose();
            }));
    return 0;
  }
  if (message == ShowDashboardMessage()) {
    if (channel_) {
      channel_->InvokeMethod("showDashboard", nullptr);
    }
    return 0;
  }
  if (message == WM_ENDSESSION && wparam) {
    // Windows is logging off or shutting down: do not block it.
    close_allowed_ = true;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
