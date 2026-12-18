#include "flutter_window.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <optional>
#include <string>

#include "app_ids.h"
#include "flutter/generated_plugin_registrant.h"

namespace {

// Shows the window anyway when Dart never took it over (it failed to start),
// so the app does not run invisibly.
constexpr UINT_PTR kShowFallbackTimer = 0x70A1;
constexpr UINT kShowFallbackMs = 10000;

// Windows "Animation effects" off (Settings > Accessibility > Visual effects).
// The Windows embedder does not pass this on to Flutter's MediaQuery.
bool ClientAreaAnimationOff() {
  BOOL on = TRUE;
  if (!::SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &on, 0)) {
    return false;
  }
  return !on;
}

}  // namespace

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
        const std::string& method = call.method_name();
        if (method == "quit") {
          result->Success();
          AllowCloseAndClose();
        } else if (method == "hwnd") {
          // Dart is up and decides when the window is shown (once its
          // first frame in the saved mode is drawn).
          ::KillTimer(GetHandle(), kShowFallbackTimer);
          result->Success(flutter::EncodableValue(
              static_cast<int64_t>(reinterpret_cast<intptr_t>(GetHandle()))));
        } else if (method == "waitForFrame") {
          // Answers once the next frame has been drawn, so Dart can show a
          // hidden window without a half laid out first frame.
          std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>
              pending(std::move(result));
          flutter_controller_->engine()->SetNextFrameCallback(
              [pending]() { pending->Success(); });
          flutter_controller_->ForceRedraw();
        } else if (method == "show") {
          ::KillTimer(GetHandle(), kShowFallbackTimer);
          Show();
          ::SetForegroundWindow(GetHandle());
          result->Success();
        } else if (method == "reduceMotion") {
          reduce_motion_ = ClientAreaAnimationOff();
          result->Success(flutter::EncodableValue(reduce_motion_));
        } else {
          result->NotImplemented();
        }
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // The window stays hidden until Dart has drawn the saved mode (widget or
  // dashboard) at its final size; see NativeShell.waitForFrame.
  ::SetTimer(GetHandle(), kShowFallbackTimer, kShowFallbackMs, nullptr);
  reduce_motion_ = ClientAreaAnimationOff();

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
  if (message == WM_TIMER && wparam == kShowFallbackTimer) {
    ::KillTimer(hwnd, kShowFallbackTimer);
    if (!::IsWindowVisible(hwnd)) {
      Show();
    }
    return 0;
  }
  if (message == WM_SETTINGCHANGE && wparam == SPI_SETCLIENTAREAANIMATION &&
      channel_) {
    const bool reduce = ClientAreaAnimationOff();
    if (reduce != reduce_motion_) {
      reduce_motion_ = reduce;
      channel_->InvokeMethod(
          "reduceMotionChanged",
          std::make_unique<flutter::EncodableValue>(reduce));
    }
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
