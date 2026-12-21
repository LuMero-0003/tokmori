#include "flutter_window.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <mmsystem.h>
#include <shellapi.h>
#include <shellscalingapi.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <memory>
#include <optional>
#include <string>

#include "app_ids.h"
#include "debug_hooks.h"
#include "flutter/generated_plugin_registrant.h"
#include "popup_menu.h"
#include "startup_entry.h"
#include "uninstall_entry.h"
#include "utils.h"
#include "module_path.h"
#include "widget_hit.h"
#include "window_state.h"

namespace {

// Whether Windows holds [hwnd] as arranged (snapped). IsWindowArranged is
// in user32 only on newer Windows 10/11; without it, a normal window that is
// not at its placement's normal rect.
bool WindowArranged(HWND hwnd) {
  using Fn = BOOL(WINAPI*)(HWND);
  static const Fn arranged = reinterpret_cast<Fn>(
      ::GetProcAddress(::GetModuleHandleW(L"user32.dll"), "IsWindowArranged"));
  if (arranged) return arranged(hwnd) != FALSE;
  WINDOWPLACEMENT wp{sizeof(wp)};
  RECT window;
  MONITORINFO mi{sizeof(mi)};
  if (!::GetWindowPlacement(hwnd, &wp) || !::GetWindowRect(hwnd, &window) ||
      !::GetMonitorInfoW(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                         &mi)) {
    return false;
  }
  const POINT origin = PlacementOrigin(
      ::GetWindowLongPtrW(hwnd, GWL_EXSTYLE), mi.rcWork, mi.rcMonitor);
  return LooksArranged(window, wp.rcNormalPosition, origin,
                       ::IsZoomed(hwnd) != FALSE, ::IsIconic(hwnd) != FALSE);
}

// Makes the hidden window's restore rect its current rect when Windows
// still holds it snapped or maximized (see PlacementAt).
void SyncPlacement(HWND hwnd) {
  WINDOWPLACEMENT wp{sizeof(wp)};
  RECT window;
  MONITORINFO mi{sizeof(mi)};
  if (!::GetWindowPlacement(hwnd, &wp) || !::GetWindowRect(hwnd, &window) ||
      !::GetMonitorInfoW(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                         &mi)) {
    return;
  }
  const POINT origin = PlacementOrigin(
      ::GetWindowLongPtrW(hwnd, GWL_EXSTYLE), mi.rcWork, mi.rcMonitor);
  const auto at = PlacementAt(wp, window, origin, WindowArranged(hwnd));
  if (at) ::SetWindowPlacement(hwnd, &*at);
}

}  // namespace

namespace {

// The screen rectangle (physical pixels) of the tray icon with id |id|
// (the tray plugin's id), or nothing when it is not on screen (hidden in a
// closed overflow flyout) or cannot be found. The plugin (nativeapi) adds
// its icons for a message-only window of this process, class
// "NativeApiHostWindow", with the icon's id as uID.
std::optional<RECT> TrayIconRect(UINT id) {
  const DWORD self = ::GetCurrentProcessId();
  HWND host = nullptr;
  while ((host = ::FindWindowExW(HWND_MESSAGE, host, L"NativeApiHostWindow",
                                 nullptr)) != nullptr) {
    DWORD pid = 0;
    ::GetWindowThreadProcessId(host, &pid);
    if (pid != self) continue;
    NOTIFYICONIDENTIFIER niid{};
    niid.cbSize = sizeof(niid);
    niid.hWnd = host;
    niid.uID = id;
    RECT r;
    if (::Shell_NotifyIconGetRect(&niid, &r) == S_OK && r.right > r.left &&
        r.bottom > r.top) {
      return r;
    }
  }
  return std::nullopt;
}

}  // namespace

namespace {

// Undocumented messages uxtheme sends to draw a caption and frame.
constexpr UINT kNcUahDrawCaption = 0x00AE;
constexpr UINT kNcUahDrawFrame = 0x00AF;

// Shows the window anyway when Dart never took it over (it failed to start),
// so the app does not run invisibly.
constexpr UINT_PTR kShowFallbackTimer = 0x70A1;
// A few seconds after the window became the widget or was hidden to the
// tray: the working set is trimmed once (see kTrimDelayMs).
constexpr UINT_PTR kTrimTimer = 0x70A2;
// The monitors checked again a second after a display message.
constexpr UINT_PTR kDisplayRecheckTimer = 0x70A3;
constexpr UINT kDisplayRecheckMs = 1000;
// A Windows-key move is reported once no further move came for this long
// (Win+arrows can take several steps: restore, then snap or move).
constexpr UINT_PTR kKeyMoveTimer = 0x70A4;
constexpr UINT kKeyMoveSettleMs = 400;
// Long enough for a mode switch (hide, re-frame, show) to settle: the
// dashboard after a switch is visible by then and is never trimmed.
constexpr UINT kTrimDelayMs = 3000;
// Posted by the engine's next-frame callback.
constexpr UINT kFrameDrawnMessage = WM_APP + 0x51;
// Posted after the monitors or their work areas change: the widget is
// brought back if it is now out of reach.
constexpr UINT kKeepReachableMessage = WM_APP + 0x52;
// A dashboard placed while hidden is shown: its visible rect made exact.
constexpr UINT kSettleVisibleMessage = WM_APP + 0x53;
// GUID_CONSOLE_DISPLAY_STATE: the display went off (0), on (1) or dim (2).
constexpr GUID kConsoleDisplayState = {
    0x6fe69556, 0x704a, 0x47a0, {0x8f, 0x24, 0xc2, 0x8d, 0x93, 0x6f, 0xda, 0x47}};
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

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif

// Undocumented but stable since Windows 10: lets DWM show the window's
// alpha as transparency (the widget's corners), as nativeapi did before.
struct AccentPolicy {
  int state;
  int flags;
  unsigned int gradient_color;
  int animation_id;
};
struct CompositionData {
  int attribute;
  void* data;
  SIZE_T size;
};
constexpr int kWcaAccentPolicy = 19;
constexpr int kAccentDisabled = 0;
constexpr int kAccentTransparentGradient = 2;

void SetAccent(HWND hwnd, int state) {
  using SetWca = BOOL(WINAPI*)(HWND, CompositionData*);
  static const auto set_wca = reinterpret_cast<SetWca>(::GetProcAddress(
      ::GetModuleHandleW(L"user32.dll"), "SetWindowCompositionAttribute"));
  if (!set_wca) return;
  AccentPolicy accent{state, state == kAccentDisabled ? 0 : 2, 0, 0};
  CompositionData data{kWcaAccentPolicy, &accent, sizeof(accent)};
  set_wca(hwnd, &data);
}

const flutter::EncodableValue* Find(const flutter::EncodableMap& map,
                                    const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

double GetDouble(const flutter::EncodableMap& map, const char* key,
                 double fallback = 0) {
  const auto* v = Find(map, key);
  if (!v) return fallback;
  if (const auto* d = std::get_if<double>(v)) return *d;
  if (const auto* i = std::get_if<int32_t>(v)) return *i;
  if (const auto* l = std::get_if<int64_t>(v)) return static_cast<double>(*l);
  return fallback;
}

bool GetBool(const flutter::EncodableMap& map, const char* key,
             bool fallback = false) {
  const auto* v = Find(map, key);
  if (!v) return fallback;
  if (const auto* b = std::get_if<bool>(v)) return *b;
  return fallback;
}

unsigned int GetColor(const flutter::EncodableMap& map, const char* key,
                      unsigned int fallback) {
  const auto* v = Find(map, key);
  if (!v) return fallback;
  if (const auto* i = std::get_if<int32_t>(v)) {
    return static_cast<unsigned int>(*i);
  }
  if (const auto* l = std::get_if<int64_t>(v)) {
    return static_cast<unsigned int>(*l);
  }
  return fallback;
}

std::wstring Utf16FromUtf8(const std::string& s) {
  if (s.empty()) return std::wstring();
  const int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                      static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(n, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                        out.data(), n);
  return out;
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
  Monitors(&last_monitors_);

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
          // first frame in the saved mode is drawn). The fallback show
          // stays armed until the window is shown: should Dart fail to
          // place it, it still appears.
          result->Success(flutter::EncodableValue(
              static_cast<int64_t>(reinterpret_cast<intptr_t>(GetHandle()))));
        } else if (method == "waitForFrame") {
          // Answers once the next frame has been drawn, so Dart can show a
          // hidden window without a half laid out first frame.
          const auto gen = RequestFrameCallback();
          frame_waiters_.push_back({gen, std::move(result)});
          flutter_controller_->ForceRedraw();
        } else if (method == "show") {
          ::KillTimer(GetHandle(), kShowFallbackTimer);
          Show();
          ::SetForegroundWindow(GetHandle());
          result->Success();
        } else if (method == "petSound") {
          // A pat of the petting easter egg (assets/pet/pat_<n>.wav),
          // played asynchronously, cutting one still playing; no index
          // stops it. Answers whether it plays.
          const auto* index = std::get_if<int32_t>(call.arguments());
          if (index) {
            result->Success(flutter::EncodableValue(PlayPetSound(*index)));
          } else {
            ::PlaySoundW(nullptr, nullptr, 0);
            result->Success(flutter::EncodableValue(true));
          }
        } else if (method == "reduceMotion") {
          reduce_motion_ = ClientAreaAnimationOff();
          result->Success(flutter::EncodableValue(reduce_motion_));
        } else if (method == "minimize") {
          ::ShowWindow(GetHandle(), SW_MINIMIZE);
          result->Success();
        } else if (method == "toggleMaximize") {
          ::ShowWindow(GetHandle(),
                       ::IsZoomed(GetHandle()) ? SW_RESTORE : SW_MAXIMIZE);
          result->Success();
        } else if (method == "syncPlacement") {
          // After the widget's rect is set on the hidden window: see
          // PlacementAt.
          ++placing_;
          SyncPlacement(GetHandle());
          --placing_;
          result->Success();
        } else if (method == "geometry") {
          result->Success(Geometry());
        } else if (method == "placeVisible") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args) {
            result->Error("bad_args", "placeVisible expects a map");
            return;
          }
          auto at = [&](const char* k) {
            return static_cast<LONG>(std::lround(GetDouble(*args, k)));
          };
          RECT got{};
          const bool ok =
              PlaceVisible(RECT{at("l"), at("t"), at("r"), at("b")}, &got);
          flutter::EncodableMap out;
          out[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
          out[flutter::EncodableValue("l")] = flutter::EncodableValue(got.left);
          out[flutter::EncodableValue("t")] = flutter::EncodableValue(got.top);
          out[flutter::EncodableValue("r")] =
              flutter::EncodableValue(got.right);
          out[flutter::EncodableValue("b")] =
              flutter::EncodableValue(got.bottom);
          result->Success(flutter::EncodableValue(out));
        } else if (method == "windowState") {
          // The dashboard snapped (arranged): its rect is not one to keep.
          flutter::EncodableMap out;
          out[flutter::EncodableValue("arranged")] =
              flutter::EncodableValue(WindowArranged(GetHandle()));
          result->Success(flutter::EncodableValue(out));
        } else if (method == "setFrame") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args) {
            result->Error("bad_args", "setFrame expects a map");
            return;
          }
          ApplyFrame(*args);
          result->Success();
        } else if (method == "startupEntry") {
          flutter::EncodableMap out;
          const auto command = ReadStartupCommand();
          const auto approved = ReadStartupApproved();
          out[flutter::EncodableValue("command")] =
              command ? flutter::EncodableValue(Utf8FromUtf16(command->c_str()))
                      : flutter::EncodableValue();
          out[flutter::EncodableValue("approved")] =
              approved ? flutter::EncodableValue(*approved)
                       : flutter::EncodableValue();
          result->Success(flutter::EncodableValue(out));
        } else if (method == "setStartupEntry") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          const auto* command =
              args ? std::get_if<std::string>(Find(*args, "command"))
                   : nullptr;
          if (!command || command->empty()) {
            result->Error("bad_args", "setStartupEntry expects a command");
            return;
          }
          result->Success(flutter::EncodableValue(WriteStartupCommand(
              Utf16FromUtf8(*command), GetBool(*args, "approve"))));
        } else if (method == "uninstallEntry") {
          const auto entry = ReadUninstallEntry();
          if (!entry) {
            result->Success();
            return;
          }
          flutter::EncodableMap m;
          m[flutter::EncodableValue("location")] =
              flutter::EncodableValue(Utf8FromUtf16(entry->location.c_str()));
          m[flutter::EncodableValue("version")] =
              flutter::EncodableValue(Utf8FromUtf16(entry->version.c_str()));
          result->Success(flutter::EncodableValue(m));
        } else if (method == "setUninstallVersion") {
          const auto* version = std::get_if<std::string>(call.arguments());
          if (!version || version->empty()) {
            result->Error("bad_args", "setUninstallVersion expects a version");
            return;
          }
          result->Success(flutter::EncodableValue(
              WriteUninstallVersion(Utf16FromUtf8(*version))));
        } else if (method == "removeStartupEntry") {
          result->Success(flutter::EncodableValue(RemoveStartupEntry()));
        } else if (method == "showMenu") {
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          const auto* list =
              args ? std::get_if<flutter::EncodableList>(Find(*args, "items"))
                   : nullptr;
          if (!args || !list) {
            result->Error("bad_args", "showMenu expects items");
            return;
          }
          std::vector<PopupMenuItem> items;
          for (const auto& v : *list) {
            const auto* m = std::get_if<flutter::EncodableMap>(&v);
            if (!m) continue;
            PopupMenuItem item;
            item.separator = GetBool(*m, "separator");
            item.id = static_cast<int>(GetDouble(*m, "id", -1));
            item.checked = GetBool(*m, "checked");
            item.disabled = GetBool(*m, "disabled");
            item.header = static_cast<int>(GetDouble(*m, "header", 0));
            item.icon = static_cast<wchar_t>(GetDouble(*m, "icon", 0));
            if (const auto* l = std::get_if<std::string>(Find(*m, "label"))) {
              item.label = Utf16FromUtf8(*l);
            }
            items.push_back(std::move(item));
          }
          PopupMenuTheme theme;
          theme.background = GetColor(*args, "background", theme.background);
          theme.text = GetColor(*args, "text", theme.text);
          theme.muted = GetColor(*args, "muted", theme.muted);
          theme.hover = GetColor(*args, "hover", theme.hover);
          theme.accent = GetColor(*args, "accent", theme.accent);
          theme.border = GetColor(*args, "border", theme.border);
          theme.shadow = GetColor(*args, "shadow", theme.shadow);
          POINT at;
          ::GetCursorPos(&at);
          const double tray_icon = GetDouble(*args, "trayIcon", -1);
          if (tray_icon >= 0) {
            at = TrayAnchorPoint(TrayIconRect(static_cast<UINT>(tray_icon)),
                                 at);
          }
          if (SyntheticInputDebug()) {
            // Posted clicks: the real cursor is elsewhere; open on the
            // window that was clicked.
            RECT r;
            ::GetWindowRect(GetHandle(), &r);
            at = {(r.left + r.right) / 2, (r.top + r.bottom) / 2};
          }
          std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>
              pending(std::move(result));
          const auto* anchor_name =
              std::get_if<std::string>(Find(*args, "anchor"));
          const PopupAnchor anchor = anchor_name && *anchor_name == "tray"
                                         ? PopupAnchor::kTray
                                         : PopupAnchor::kPointer;
          ShowPopupMenu(GetHandle(), at, std::move(items), theme,
                        !GetBool(*args, "reduceMotion"), anchor,
                        [pending](int id) {
                          // null: dismissed; kPopupNotShown: refused.
                          pending->Success(
                              id == -1 ? flutter::EncodableValue()
                                       : flutter::EncodableValue(id));
                        });
        } else {
          result->NotImplemented();
        }
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  child_ = flutter_controller_->view()->GetNativeWindow();
  ::SetWindowSubclass(child_, ChildSubclassProc, 1,
                      reinterpret_cast<DWORD_PTR>(this));

  // The window stays hidden until Dart has drawn the saved mode (widget or
  // dashboard) at its final size; see NativeShell.waitForFrame.
  ::SetTimer(GetHandle(), kShowFallbackTimer, kShowFallbackMs, nullptr);
  RequestFrameCallback();
  display_notify_ = ::RegisterPowerSettingNotification(
      GetHandle(), &kConsoleDisplayState, DEVICE_NOTIFY_WINDOW_HANDLE);
  reduce_motion_ = ClientAreaAnimationOff();

  return true;
}

FrameGate::Gen FlutterWindow::RequestFrameCallback() {
  const auto gen = frame_gate_.Request();
  if (!flutter_controller_) return gen;
  // Posted, so the work happens on this thread whatever thread the engine
  // calls back on; a window gone meanwhile just drops the message. The
  // engine keeps one next-frame callback: a newer request replaces an
  // older one, whose waits the newer frame then answers.
  const HWND hwnd = GetHandle();
  flutter_controller_->engine()->SetNextFrameCallback([hwnd, gen]() {
    ::PostMessageW(hwnd, kFrameDrawnMessage, static_cast<WPARAM>(gen), 0);
  });
  return gen;
}

void FlutterWindow::OnFrameDrawn(FrameGate::Gen gen) {
  const bool repaint = frame_gate_.Drawn(gen);
  std::vector<FrameWaiter> waiting;
  for (auto& waiter : frame_waiters_) {
    if (frame_gate_.IsDone(waiter.gen)) {
      waiter.result->Success();
    } else {
      waiting.push_back(std::move(waiter));
    }
  }
  frame_waiters_ = std::move(waiting);
  if (repaint) Repaint();
}

void FlutterWindow::Repaint() {
  const HWND hwnd = GetHandle();
  if (!hwnd || !::IsWindowVisible(hwnd)) return;
  if (flutter_controller_) flutter_controller_->ForceRedraw();
  ::RedrawWindow(hwnd, nullptr, nullptr,
                 RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_FRAME | RDW_UPDATENOW);
}

void FlutterWindow::AllowCloseAndClose() {
  close_allowed_ = true;
  // Posted, so the Dart call that asked for it returns first.
  ::PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
}

double FlutterWindow::Scale() {
  const UINT dpi = ::GetDpiForWindow(GetHandle());
  return dpi ? dpi / 96.0 : 1.0;
}

void FlutterWindow::ApplyFrame(const flutter::EncodableMap& args) {
  HWND hwnd = GetHandle();
  const auto* mode = std::get_if<std::string>(Find(args, "mode"));
  const FrameMode next =
      mode && *mode == "widget" ? FrameMode::kWidget : FrameMode::kDashboard;
  caption_height_ = GetDouble(args, "captionHeight");
  caption_left_inset_ = GetDouble(args, "captionLeftInset");
  caption_right_inset_ = GetDouble(args, "captionRightInset");
  maxbtn_right_ = GetDouble(args, "maxButtonRight");
  maxbtn_top_ = GetDouble(args, "maxButtonTop");
  maxbtn_width_ = GetDouble(args, "maxButtonWidth");
  maxbtn_height_ = GetDouble(args, "maxButtonHeight");
  widget_resizable_ = GetBool(args, "resizable");
  snap_edges_ = GetBool(args, "snapEdges");
  shape_width_ = GetDouble(args, "shapeWidth");
  shape_inset_ = GetDouble(args, "shapeInset");
  shape_radius_ = GetDouble(args, "shapeRadius");
  aspect_ = GetDouble(args, "aspect");
  min_width_ = GetDouble(args, "minWidth");
  min_height_ = GetDouble(args, "minHeight");
  max_width_ = GetDouble(args, "maxWidth");
  max_height_ = GetDouble(args, "maxHeight");
  const BOOL dark = GetBool(args, "dark") ? TRUE : FALSE;
  ::DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark,
                          sizeof(dark));
  if (next == frame_mode_ && !GetBool(args, "force")) return;
  frame_mode_ = next;
  if (next == FrameMode::kWidget) {
    ::SetTimer(hwnd, kTrimTimer, kTrimDelayMs, nullptr);
  }

  LONG_PTR style = ::GetWindowLongPtrW(hwnd, GWL_STYLE);
  LONG_PTR ex = ::GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
  const LONG_PTR keep = style & (WS_VISIBLE | WS_CLIPSIBLINGS |
                                 WS_CLIPCHILDREN | WS_MINIMIZE | WS_MAXIMIZE);
  if (next == FrameMode::kWidget) {
    // The (hidden) window leaves a maximized dashboard behind: the widget
    // is never maximized.
    // A plain popup: no caption (no snapping while dragged), no frame, no
    // taskbar button. Its edges resize through HitTest.
    style = (keep & ~static_cast<LONG_PTR>(WS_MAXIMIZE | WS_MINIMIZE)) |
            WS_POPUP;
    ex = (ex & ~WS_EX_APPWINDOW) | WS_EX_TOOLWINDOW;
  } else {
    // A normal window whose caption is drawn by Flutter: WM_NCCALCSIZE
    // gives the caption to the client area; resize, snap, Win+arrows and
    // the min/max animations stay Windows'.
    style = (keep & ~WS_POPUP) | WS_OVERLAPPEDWINDOW;
    ex = (ex & ~WS_EX_TOOLWINDOW) | WS_EX_APPWINDOW;
  }
  ::SetWindowLongPtrW(hwnd, GWL_STYLE, style);
  ::SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex);

  const bool widget = next == FrameMode::kWidget;
  // Widget: DWM draws no frame or shadow and shows the window's alpha
  // (the transparent corners around the card).
  const DWMNCRENDERINGPOLICY policy =
      widget ? DWMNCRP_DISABLED : DWMNCRP_USEWINDOWSTYLE;
  ::DwmSetWindowAttribute(hwnd, DWMWA_NCRENDERING_POLICY, &policy,
                          sizeof(policy));
  const MARGINS margins = widget ? MARGINS{-1, -1, -1, -1}
                                 : MARGINS{0, 0, 0, 0};
  ::DwmExtendFrameIntoClientArea(hwnd, &margins);
  SetAccent(hwnd, widget ? kAccentTransparentGradient : kAccentDisabled);
  const DWORD corner = widget ? 1 /* DWMWCP_DONOTROUND */ : 0;
  ::DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner,
                          sizeof(corner));
  ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                     SWP_NOACTIVATE | SWP_NOOWNERZORDER);
}

bool FlutterWindow::PlayPetSound(int index) {
  if (index < 0 || index >= static_cast<int>(pet_sounds_.size())) {
    return false;
  }
  std::vector<char>& wav = pet_sounds_[index];
  if (wav.empty()) {
    // Read once and kept: an async PlaySound from memory reads the
    // buffer while it plays. Any install path length works this way
    // (PlaySound's own file name is limited to MAX_PATH).
    std::wstring path = GrowingPath([](wchar_t* buf, DWORD size) {
      return ::GetModuleFileNameW(nullptr, buf, size);
    });
    if (path.empty()) return false;
    path.resize(path.find_last_of(L'\\') + 1);
    path += L"data\\flutter_assets\\assets\\pet\\pat_" +
            std::to_wstring(index) + L".wav";
    HANDLE file = ::CreateFileW(OpenablePath(path).c_str(), GENERIC_READ,
                                FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                                FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    LARGE_INTEGER size{};
    bool ok = ::GetFileSizeEx(file, &size) && size.QuadPart > 0 &&
              size.QuadPart < (1 << 20);
    if (ok) {
      wav.resize(static_cast<size_t>(size.QuadPart));
      DWORD read = 0;
      ok = ::ReadFile(file, wav.data(), static_cast<DWORD>(wav.size()), &read,
                      nullptr) &&
           read == wav.size();
    }
    ::CloseHandle(file);
    if (!ok) {
      wav.clear();
      return false;
    }
  }
  return ::PlaySoundW(reinterpret_cast<LPCWSTR>(wav.data()), nullptr,
                      SND_MEMORY | SND_ASYNC | SND_NODEFAULT) != FALSE;
}

bool FlutterWindow::Monitors(std::vector<MonitorShot>* out) {
  struct Read {
    std::vector<MonitorShot> shots;
    size_t enumerated = 0;
  } read;
  const BOOL ok = ::EnumDisplayMonitors(
      nullptr, nullptr,
      [](HMONITOR mon, HDC, LPRECT, LPARAM data) -> BOOL {
        auto* r = reinterpret_cast<Read*>(data);
        ++r->enumerated;
        MONITORINFO mi{sizeof(mi)};
        UINT dx = 0, dy = 0;
        // A monitor that cannot be read leaves the snapshot incomplete.
        if (!::GetMonitorInfoW(mon, &mi) ||
            FAILED(::GetDpiForMonitor(mon, MDT_EFFECTIVE_DPI, &dx, &dy))) {
          return TRUE;
        }
        MonitorShot s;
        s.monitor = mi.rcMonitor;
        s.work = mi.rcWork;
        s.dpi = dx;
        s.primary = (mi.dwFlags & MONITORINFOF_PRIMARY) != 0;
        r->shots.push_back(s);
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&read));
  out->clear();
  if (!CompleteSnapshot(ok, read.enumerated, read.shots) ||
      !UsableMonitors(read.shots)) {
    return false;
  }
  *out = std::move(read.shots);
  return true;
}

std::vector<RECT> FlutterWindow::WorkAreas() {
  std::vector<MonitorShot> shots;
  Monitors(&shots);
  std::vector<RECT> works;
  for (const auto& m : shots) works.push_back(m.work);
  return works;
}

bool FlutterWindow::Managed() {
  const HWND hwnd = GetHandle();
  return ::IsIconic(hwnd) || ::IsZoomed(hwnd) || WindowArranged(hwnd);
}

void FlutterWindow::ReportUserPlaced(bool moved) {
  if (!channel_) return;
  flutter::EncodableMap m;
  m[flutter::EncodableValue("moved")] = flutter::EncodableValue(moved);
  m[flutter::EncodableValue("geometry")] = Geometry();
  channel_->InvokeMethod("userPlaced",
                         std::make_unique<flutter::EncodableValue>(m));
}

void FlutterWindow::KeepDashboardInside() {
  const HWND hwnd = GetHandle();
  if (frame_mode_ != FrameMode::kDashboard || !::IsWindowVisible(hwnd) ||
      in_size_move_ || Managed()) {
    return;
  }
  std::vector<MonitorShot> shots;
  if (!Monitors(&shots)) return;
  const RECT v = VisibleRect();
  // Only a window on no work area at all: one the user left across
  // monitors or partly off a screen stays where it is.
  if (TouchesAWorkArea(v, shots)) return;
  MONITORINFO mi{sizeof(mi)};
  if (!::GetMonitorInfoW(::MonitorFromRect(&v, MONITOR_DEFAULTTONEAREST),
                         &mi)) {
    return;
  }
  RECT got;
  PlaceVisible(FitInside(v, mi.rcWork), &got);
}

double FlutterWindow::WidgetInsetRatio() const {
  return shape_width_ > 0 ? shape_inset_ / shape_width_ : 0;
}

EdgeInsets FlutterWindow::InsetsAt(UINT dpi, LONG visible_w) {
  if (frame_mode_ == FrameMode::kWidget) {
    return WidgetInsetsForVisible(visible_w, WidgetInsetRatio());
  }
  if (dash_insets_dpi_ != 0) {
    return ScaledInsets(dash_insets_, dash_insets_dpi_, dpi);
  }
  // Never shown yet: the sizing border Windows keeps outside the visible
  // frame on the sides and the bottom (the caption is the client's).
  const int b = ::GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) +
                ::GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi) - 1;
  return EdgeInsets{b, 0, b, b};
}

RECT FlutterWindow::VisibleRect() {
  const HWND hwnd = GetHandle();
  RECT wr{};
  ::GetWindowRect(hwnd, &wr);
  if (frame_mode_ == FrameMode::kWidget) {
    const EdgeInsets in = VisibleInsets(wr);
    return RECT{wr.left + in.left, wr.top + in.top, wr.right - in.right,
                wr.bottom - in.bottom};
  }
  RECT ext{};
  if (::IsWindowVisible(hwnd) && !::IsIconic(hwnd) &&
      SUCCEEDED(::DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS,
                                        &ext, sizeof(ext)))) {
    if (!::IsZoomed(hwnd)) {
      dash_insets_ = EdgeInsets{ext.left - wr.left, ext.top - wr.top,
                                wr.right - ext.right, wr.bottom - ext.bottom};
      dash_insets_dpi_ = ::GetDpiForWindow(hwnd);
    }
    return ext;
  }
  const EdgeInsets in = InsetsAt(::GetDpiForWindow(hwnd), wr.right - wr.left);
  return RECT{wr.left + in.left, wr.top + in.top, wr.right - in.right,
              wr.bottom - in.bottom};
}

bool FlutterWindow::PlaceVisible(RECT v, RECT* got_visible) {
  const HWND hwnd = GetHandle();
  std::vector<MonitorShot> shots;
  // Never during the user's drag (Dart waits for its end), never onto a
  // monitor that is gone since Dart read them.
  if (in_size_move_ || !Monitors(&shots) || !OnAWorkArea(v, shots, 1)) {
    *got_visible = VisibleRect();
    return false;
  }
  const HMONITOR mon = ::MonitorFromRect(&v, MONITOR_DEFAULTTONEAREST);
  UINT dpi = 96, dy = 96;
  if (FAILED(::GetDpiForMonitor(mon, MDT_EFFECTIVE_DPI, &dpi, &dy))) {
    dpi = ::GetDpiForWindow(hwnd);
  }
  const RECT w = WindowForVisible(v, InsetsAt(dpi, v.right - v.left));
  ++placing_;
  placing_monitor_ = mon;
  const UINT flags = SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER;
  bool set = ::SetWindowPos(hwnd, nullptr, w.left, w.top, w.right - w.left,
                            w.bottom - w.top, flags) != FALSE;
  // Moved onto a monitor of another scale: WM_DPICHANGED took Windows'
  // suggested size. The rect asked for is already the destination's.
  RECT got{};
  if (set && ::GetWindowRect(hwnd, &got) &&
      !display_geometry::SameRect(got, w)) {
    set = ::SetWindowPos(hwnd, nullptr, w.left, w.top, w.right - w.left,
                         w.bottom - w.top, flags) != FALSE;
  }
  placing_monitor_ = nullptr;
  --placing_;
  // Hidden, the dashboard's invisible borders cannot be measured: the
  // placement is checked again once it is shown.
  if (frame_mode_ == FrameMode::kDashboard && !::IsWindowVisible(hwnd)) {
    settle_visible_ = v;
  } else {
    settle_visible_.reset();
  }
  *got_visible = VisibleRect();
  // Hidden dashboard insets are estimated: a few px off until shown.
  const LONG tol = settle_visible_ ? 3 : 2;
  return set && NearlySame(*got_visible, v, tol);
}

bool FlutterWindow::DisplaysChanged() {
  std::vector<MonitorShot> now;
  if (Monitors(&now)) {
    if (SameMonitors(now, last_monitors_)) return false;
    last_monitors_ = std::move(now);
  }
  // Changed, or unreadable (being reconfigured): Dart retries until it
  // can place against them; the last readable ones stay the baseline.
  if (channel_) channel_->InvokeMethod("displayChanged", nullptr);
  return true;
}

flutter::EncodableValue FlutterWindow::Geometry() {
  using flutter::EncodableMap;
  using flutter::EncodableValue;
  auto rect = [](EncodableMap& m, const char* p, const RECT& r) {
    const std::string s(p);
    m[EncodableValue(s + "l")] = EncodableValue(static_cast<int32_t>(r.left));
    m[EncodableValue(s + "t")] = EncodableValue(static_cast<int32_t>(r.top));
    m[EncodableValue(s + "r")] = EncodableValue(static_cast<int32_t>(r.right));
    m[EncodableValue(s + "b")] =
        EncodableValue(static_cast<int32_t>(r.bottom));
  };
  flutter::EncodableList monitors;
  std::vector<MonitorShot> shots;
  // Unreadable: no monitors, which Dart takes as "not now". Readable: the
  // baseline display changes are told against, so it stays in step.
  if (Monitors(&shots)) last_monitors_ = shots;
  for (const auto& m : shots) {
    EncodableMap e;
    rect(e, "", m.monitor);
    rect(e, "w", m.work);
    e[EncodableValue("dpi")] = EncodableValue(static_cast<int32_t>(m.dpi));
    e[EncodableValue("primary")] = EncodableValue(m.primary);
    monitors.push_back(EncodableValue(e));
  }
  const HWND hwnd = GetHandle();
  EncodableMap w;
  RECT wr{};
  ::GetWindowRect(hwnd, &wr);
  rect(w, "", wr);
  rect(w, "v", VisibleRect());
  w[EncodableValue("dpi")] =
      EncodableValue(static_cast<int32_t>(::GetDpiForWindow(hwnd)));
  w[EncodableValue("visible")] = EncodableValue(::IsWindowVisible(hwnd) != 0);
  w[EncodableValue("minimized")] = EncodableValue(::IsIconic(hwnd) != 0);
  w[EncodableValue("maximized")] = EncodableValue(::IsZoomed(hwnd) != 0);
  w[EncodableValue("arranged")] = EncodableValue(WindowArranged(hwnd));
  w[EncodableValue("inMoveLoop")] = EncodableValue(in_size_move_);
  EncodableMap out;
  out[EncodableValue("monitors")] = EncodableValue(monitors);
  out[EncodableValue("window")] = EncodableValue(w);
  return EncodableValue(out);
}

EdgeInsets FlutterWindow::VisibleInsets(RECT r) {
  if (frame_mode_ == FrameMode::kWidget) {
    const LONG inset = static_cast<LONG>(std::lround(
        WidgetShapeFor(r.right - r.left, Scale(), shape_width_, shape_inset_,
                       shape_radius_)
            .inset));
    return EdgeInsets{inset, inset, inset, inset};
  }
  // The dashboard: what DWM draws of it, without the invisible borders.
  RECT wr, visible;
  const HWND hwnd = GetHandle();
  if (!::GetWindowRect(hwnd, &wr) ||
      FAILED(::DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS,
                                     &visible, sizeof(visible)))) {
    return EdgeInsets{};
  }
  return EdgeInsets{visible.left - wr.left, visible.top - wr.top,
                    wr.right - visible.right, wr.bottom - visible.bottom};
}

bool FlutterWindow::WinKeyDown() {
  return ((::GetAsyncKeyState(VK_LWIN) | ::GetAsyncKeyState(VK_RWIN)) &
          0x8000) != 0;
}

bool FlutterWindow::SnapNow() const {
  return snap_edges_ && (::GetAsyncKeyState(VK_MENU) & 0x8000) == 0;
}

RECT FlutterWindow::KeepReachable(RECT r) {
  const std::vector<RECT> works = WorkAreas();
  const double inset =
      WidgetShapeFor(r.right - r.left, Scale(), shape_width_, shape_inset_,
                     shape_radius_)
          .inset;
  return KeepWidgetReachable(r, inset, works.data(), works.size());
}

LRESULT FlutterWindow::HitTest(POINT screen) {
  HWND hwnd = GetHandle();
  POINT p = screen;
  ::ScreenToClient(hwnd, &p);
  RECT client;
  ::GetClientRect(hwnd, &client);
  if (!::PtInRect(&client, p)) return HTNOWHERE;
  const double s = Scale();
  const LONG w = client.right;
  const LONG h = client.bottom;
  if (frame_mode_ == FrameMode::kDashboard) {
    if (!::IsZoomed(hwnd)) {
      // The caption took the top frame's place: its resize band is here.
      const UINT dpi = ::GetDpiForWindow(hwnd);
      const int band = ::GetSystemMetricsForDpi(SM_CYFRAME, dpi) +
                       ::GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
      if (p.y < band) {
        if (p.x < band * 2) return HTTOPLEFT;
        if (p.x >= w - band * 2) return HTTOPRIGHT;
        return HTTOP;
      }
    }
    if (maxbtn_width_ > 0) {
      const double right = w - maxbtn_right_ * s;
      const double top = maxbtn_top_ * s;
      if (p.x >= right - maxbtn_width_ * s && p.x < right && p.y >= top &&
          p.y < top + maxbtn_height_ * s) {
        return HTMAXBUTTON;
      }
    }
    if (p.y < caption_height_ * s && p.x >= caption_left_inset_ * s &&
        p.x < w - caption_right_inset_ * s) {
      return HTCAPTION;
    }
    return HTCLIENT;
  }
  if (frame_mode_ == FrameMode::kWidget && widget_resizable_) {
    // Along the card's visible rounded outline only (widget_hit.h).
    return WidgetHit(p, w, h,
                     WidgetShapeFor(w, s, shape_width_, shape_inset_,
                                    shape_radius_));
  }
  return HTCLIENT;
}

LRESULT CALLBACK FlutterWindow::ChildSubclassProc(HWND hwnd, UINT message,
                                                  WPARAM wparam,
                                                  LPARAM lparam, UINT_PTR id,
                                                  DWORD_PTR data) {
  if (message == WM_NCHITTEST) {
    auto* self = reinterpret_cast<FlutterWindow*>(data);
    const POINT p{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
    const LRESULT hit = self->HitTest(p);
    if (hit != HTCLIENT && hit != HTNOWHERE) return HTTRANSPARENT;
  } else if (message == WM_NCDESTROY) {
    ::RemoveWindowSubclass(hwnd, ChildSubclassProc, id);
  } else if (message == WM_MOUSELEAVE && SyntheticInputDebug()) {
    return 0;
  }
  return ::DefSubclassProc(hwnd, message, wparam, lparam);
}

void FlutterWindow::SetMaxButtonState(ButtonState state) {
  if (state == max_state_) return;
  max_state_ = state;
  if (!channel_) return;
  const char* name = state == ButtonState::kPressed ? "pressed"
                     : state == ButtonState::kHover ? "hover"
                                                    : "none";
  channel_->InvokeMethod("maxButton",
                         std::make_unique<flutter::EncodableValue>(name));
}

void FlutterWindow::OnDestroy() {
  ClosePopupMenu();
  if (display_notify_) {
    ::UnregisterPowerSettingNotification(display_notify_);
    display_notify_ = nullptr;
  }
  // Unanswered waits end with the window.
  for (auto& waiter : frame_waiters_) {
    waiter.result->Error("closed", "window closed before a frame was drawn");
  }
  frame_waiters_.clear();
  // Destroying the channel does not unregister its handler, which holds
  // this window: no call reaches it during teardown.
  if (channel_) channel_->SetMethodCallHandler(nullptr);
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
  // A request to quit from outside (the installer, see QuitMessage): the
  // same quit path as the tray menu, which saves what is pending before the
  // window closes. The sender waits for the process to end.
  if (message == QuitMessage()) {
    if (!channel_) {
      AllowCloseAndClose();
      return 0;
    }
    channel_->InvokeMethod(
        "quitRequested", nullptr,
        std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
            nullptr,
            [this](const std::string&, const std::string&,
                   const flutter::EncodableValue*) { AllowCloseAndClose(); },
            [this]() { AllowCloseAndClose(); }));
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
  if (message == kFrameDrawnMessage) {
    OnFrameDrawn(static_cast<FrameGate::Gen>(wparam));
    return 0;
  }
  if (message == kKeepReachableMessage) {
    RECT wr;
    KeepDashboardInside();
    if (frame_mode_ == FrameMode::kWidget && ::IsWindowVisible(hwnd) &&
        !in_size_move_ && ::GetWindowRect(hwnd, &wr)) {
      // On no work area at all (moved there while the displays changed):
      // fully back inside the nearest one.
      const std::vector<RECT> works = WorkAreas();
      const RECT to = RecoverWidget(
          wr,
          WidgetShapeFor(wr.right - wr.left, Scale(), shape_width_,
                         shape_inset_, shape_radius_)
              .inset,
          works.data(), works.size());
      if (to.left != wr.left || to.top != wr.top) {
        ++placing_;
        ::SetWindowPos(hwnd, nullptr, to.left, to.top, 0, 0,
                       SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        --placing_;
      }
    }
    return 0;
  }
  if (message == WM_TIMER && wparam == kDisplayRecheckTimer) {
    ::KillTimer(hwnd, kDisplayRecheckTimer);
    DisplaysChanged();
    ::PostMessageW(hwnd, kKeepReachableMessage, 0, 0);
    return 0;
  }
  if (message == kSettleVisibleMessage) {
    const auto want = settle_visible_;
    settle_visible_.reset();
    if (want && frame_mode_ == FrameMode::kDashboard &&
        ::IsWindowVisible(hwnd) && !::IsZoomed(hwnd) && !::IsIconic(hwnd)) {
      const RECT now = VisibleRect();  // measures the borders
      RECT got{};
      if (!display_geometry::SameRect(now, *want)) PlaceVisible(*want, &got);
    }
    return 0;
  }
  if (message == WM_TIMER && wparam == kKeyMoveTimer) {
    ::KillTimer(hwnd, kKeyMoveTimer);
    if (key_move_ && !in_size_move_) ReportUserPlaced(true);
    key_move_ = false;
    return 0;
  }
  if (message == WM_ENTERSIZEMOVE) {
    in_size_move_ = true;
    loop_moved_ = false;
    settle_visible_.reset();
    last_moving_.reset();
    // A drag takes over from a keyboard move still settling.
    key_move_ = false;
    ::KillTimer(hwnd, kKeyMoveTimer);
  }
  if (message == WM_EXITSIZEMOVE) {
    in_size_move_ = false;
    RECT wr;
    if (frame_mode_ == FrameMode::kWidget && last_moving_ &&
        ::GetWindowRect(hwnd, &wr)) {
      // Windows kept the top on the screen at the end of the loop: the
      // card snapped to the top edge goes back onto it.
      const LONG margin = static_cast<LONG>(
          std::ceil(WidgetShapeFor(wr.right - wr.left, Scale(), shape_width_,
                                   shape_inset_, shape_radius_)
                        .inset));
      if (const auto back = SnappedPlaceAfterLoop(wr, *last_moving_, margin)) {
        ++placing_;
        ::SetWindowPos(hwnd, nullptr, back->left, back->top, 0, 0,
                       SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        --placing_;
      }
    }
    last_moving_.reset();
    if (frame_mode_ == FrameMode::kWidget && ::GetWindowRect(hwnd, &wr)) {
      // A resize keeps the opposite edge where it was, which may be off
      // the screen: enough of the card is brought back before the place
      // is reported.
      const RECT to = KeepReachable(wr);
      if (to.left != wr.left || to.top != wr.top) {
        ++placing_;
        ::SetWindowPos(hwnd, nullptr, to.left, to.top, 0, 0,
                       SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        --placing_;
      }
    }
    // Dragged or resized by the user: the place to keep, as left. Not
    // moved: Dart makes a placement it held during the drag.
    ReportUserPlaced(loop_moved_);
    loop_moved_ = false;
  }
  if (message == WM_DISPLAYCHANGE ||
      (message == WM_SETTINGCHANGE && wparam == SPI_SETWORKAREA) ||
      message == WM_DPICHANGED) {
    // Only a change of the monitors themselves (count, place, resolution,
    // scale, work area) is a display change: a DPI change from the window
    // crossing to a monitor of another scale is not. Checked again a
    // little later, as Windows may still be applying it.
    if (DisplaysChanged()) {
      // Windows relocating the window is not a keyboard move.
      key_move_ = false;
      ::KillTimer(hwnd, kKeyMoveTimer);
    }
    // Whatever changed (or did not): a window left on no work area comes
    // back. Only a window off them all moves; nothing is saved.
    ::PostMessageW(hwnd, kKeepReachableMessage, 0, 0);
    ::SetTimer(hwnd, kDisplayRecheckTimer, kDisplayRecheckMs, nullptr);
  }
  if (message == WM_WINDOWPOSCHANGED) {
    const auto* pos = reinterpret_cast<const WINDOWPOS*>(lparam);
    if ((pos->flags & (SWP_NOMOVE | SWP_NOSIZE)) !=
            (SWP_NOMOVE | SWP_NOSIZE) &&
        placing_ == 0) {
      if (in_size_move_) {
        loop_moved_ = true;
      } else if ((key_move_ || WinKeyDown()) && ::IsWindowVisible(hwnd) &&
                 ::GetForegroundWindow() == hwnd && !DisplaysChanged()) {
        // Moved outside a drag, by neither us nor a display change, while
        // the Windows key is held (Win+arrows, Win+Shift+arrows), or as a
        // further step of such a move: reported once the moves settle,
        // with the window as it ends up. A key released before Windows
        // moves the window is missed: that move is not remembered (no
        // keyboard hook is installed for this).
        key_move_ = true;
        ::SetTimer(hwnd, kKeyMoveTimer, kKeyMoveSettleMs, nullptr);
      }
    }
    // Back to normal from minimized, maximized or snapped, however that
    // came about: a placement Dart held meanwhile is made now.
    const bool managed = Managed();
    if (was_managed_ && !managed && channel_) {
      channel_->InvokeMethod("windowNormal", nullptr);
    }
    was_managed_ = managed;
  }
  if (message == WM_SHOWWINDOW && wparam == FALSE) {
    // Hidden (to the tray, or for a mode switch): a menu it opened goes
    // too, so none is left over a window that is not there.
    ClosePopupMenu();
    ::SetTimer(hwnd, kTrimTimer, kTrimDelayMs, nullptr);
  }
  if (message == WM_TIMER && wparam == kTrimTimer) {
    ::KillTimer(hwnd, kTrimTimer);
    // Still the widget, or still hidden: what start-up and the dashboard
    // touched leaves the working set (Task Manager's "Memory"). Pages
    // still in use come back as soft faults from the standby list; the
    // commit charge is unchanged.
    if (frame_mode_ == FrameMode::kWidget || !::IsWindowVisible(hwnd)) {
      ::SetProcessWorkingSetSize(::GetCurrentProcess(),
                                 static_cast<SIZE_T>(-1),
                                 static_cast<SIZE_T>(-1));
    }
    return 0;
  }
  if (message == WM_SHOWWINDOW && wparam == TRUE) {
    ::KillTimer(hwnd, kShowFallbackTimer);
    // Any show (Dart's, nativeapi's show/showInactive, the fallback timer)
    // before the frame it waited for: repaint when that frame comes.
    frame_gate_.Shown();
  }
  if (message == WM_WINDOWPOSCHANGED &&
      frame_mode_ == FrameMode::kDashboard && settle_visible_ &&
      (reinterpret_cast<const WINDOWPOS*>(lparam)->flags & SWP_SHOWWINDOW)) {
    ::PostMessageW(hwnd, kSettleVisibleMessage, 0, 0);
  }
  if (message == WM_WINDOWPOSCHANGED &&
      (reinterpret_cast<const WINDOWPOS*>(lparam)->flags & SWP_SHOWWINDOW)) {
    // Shown again: a monitor may have gone while it was hidden (the
    // display change check skips a hidden window). Checked here, once
    // the window is visible, not on WM_SHOWWINDOW, which comes before.
    ::PostMessageW(hwnd, kKeepReachableMessage, 0, 0);
  }
  if (message == WM_POWERBROADCAST && wparam == PBT_POWERSETTINGCHANGE) {
    const auto* setting = reinterpret_cast<const POWERBROADCAST_SETTING*>(lparam);
    if (setting && IsEqualGUID(setting->PowerSetting, kConsoleDisplayState) &&
        setting->DataLength >= sizeof(DWORD) &&
        *reinterpret_cast<const DWORD*>(setting->Data) != 0) {
      Repaint();
    }
    return TRUE;
  }
  if (message == WM_DISPLAYCHANGE) {
    Repaint();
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
  if (message == WM_SIZE && channel_) {
    const bool zoomed = wparam == SIZE_MAXIMIZED;
    if (wparam != SIZE_MINIMIZED && zoomed != maximized_) {
      maximized_ = zoomed;
      channel_->InvokeMethod("maximizedChanged",
                             std::make_unique<flutter::EncodableValue>(zoomed));
    }
  }
  if (frame_mode_ != FrameMode::kNone) {
    switch (message) {
      case WM_NCCALCSIZE: {
        if (!wparam) break;
        auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
        if (frame_mode_ == FrameMode::kWidget) {
          // No frame at all: the client is the whole window.
          return 0;
        }
        // Default frame, except the caption: the client starts at the top.
        const LONG top = params->rgrc[0].top;
        ::DefWindowProcW(hwnd, message, wparam, lparam);
        params->rgrc[0].top = top;
        if (::IsZoomed(hwnd)) {
          // A maximized window hangs its frame off the screen; keep the
          // header on it.
          const UINT dpi = ::GetDpiForWindow(hwnd);
          params->rgrc[0].top +=
              ::GetSystemMetricsForDpi(SM_CYFRAME, dpi) +
              ::GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
        }
        return 0;
      }
      case WM_NCHITTEST: {
        const LRESULT def = ::DefWindowProcW(hwnd, message, wparam, lparam);
        if (def != HTCLIENT) return def;
        const LRESULT hit =
            HitTest(POINT{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)});
        return hit == HTNOWHERE ? def : hit;
      }
      case WM_NCACTIVATE:
        // Widget: DWM does not draw its non-client area (that keeps the
        // corners transparent), so DefWindowProc would paint a classic
        // caption over the card whenever activation changes (right-click
        // menu, drag, focus). lParam -1 updates the state without painting.
        if (frame_mode_ == FrameMode::kWidget) {
          return ::DefWindowProcW(hwnd, message, wparam, -1);
        }
        break;
      case WM_NCPAINT:
      case kNcUahDrawCaption:
      case kNcUahDrawFrame:
        // Same: nothing of a frame is ever painted on the widget.
        if (frame_mode_ == FrameMode::kWidget) return 0;
        break;
      case WM_SETTEXT:
      case WM_SETICON: {
        // DefWindowProc repaints the caption after changing the title or
        // icon; hide the style bit it checks while it does.
        if (frame_mode_ != FrameMode::kWidget) break;
        const LONG_PTR style = ::GetWindowLongPtrW(hwnd, GWL_STYLE);
        ::SetWindowLongPtrW(hwnd, GWL_STYLE, style & ~WS_VISIBLE);
        const LRESULT r = ::DefWindowProcW(hwnd, message, wparam, lparam);
        ::SetWindowLongPtrW(hwnd, GWL_STYLE, style);
        return r;
      }
      // The dashboard's maximize button is a non-client HTMAXBUTTON (see
      // maxbtn_width_): hover and press come here, not to Flutter, and the
      // click is handled here so it happens exactly once. DefWindowProc
      // must not see the button down, or it would run its own classic
      // button loop.
      case WM_NCMOUSEMOVE:
        if (frame_mode_ != FrameMode::kDashboard) break;
        if (wparam == HTMAXBUTTON) {
          if (max_state_ == ButtonState::kNone) {
            TRACKMOUSEEVENT track{sizeof(track), TME_LEAVE | TME_NONCLIENT,
                                  hwnd, 0};
            ::TrackMouseEvent(&track);
          }
          if (max_state_ != ButtonState::kPressed) {
            SetMaxButtonState(ButtonState::kHover);
          }
        } else {
          SetMaxButtonState(ButtonState::kNone);
        }
        break;
      case WM_NCMOUSELEAVE:
        if (frame_mode_ == FrameMode::kDashboard) {
          SetMaxButtonState(ButtonState::kNone);
        }
        break;
      case WM_NCLBUTTONDOWN:
      case WM_NCLBUTTONDBLCLK:
        if (frame_mode_ == FrameMode::kDashboard && wparam == HTMAXBUTTON) {
          SetMaxButtonState(ButtonState::kPressed);
          return 0;
        }
        SetMaxButtonState(ButtonState::kNone);
        break;
      case WM_NCLBUTTONUP:
        if (frame_mode_ == FrameMode::kDashboard && wparam == HTMAXBUTTON) {
          // Also without our own button down: while the Snap Layouts
          // flyout is open, Explorer's overlay takes the press and only
          // the release reaches the window. A drag that ends here never
          // comes as WM_NCLBUTTONUP (the caption's move loop or the
          // Flutter view's capture gets it).
          SetMaxButtonState(ButtonState::kHover);
          ::ShowWindow(hwnd, ::IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
          return 0;
        }
        SetMaxButtonState(ButtonState::kNone);
        break;
      case WM_ERASEBKGND:
        // The Flutter view covers the whole client area. Erasing here
        // (with a class brush and no WS_CLIPCHILDREN) would paint over it
        // on every resize step.
        return 1;
      case WM_GETMINMAXINFO: {
        auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
        const double s = Scale();
        // The limits are for what Flutter draws: add the side and bottom
        // frame (none for the widget).
        RECT wr, cr;
        ::GetWindowRect(hwnd, &wr);
        ::GetClientRect(hwnd, &cr);
        const LONG fx = (wr.right - wr.left) - cr.right;
        const LONG fy = (wr.bottom - wr.top) - cr.bottom;
        if (min_width_ > 0) {
          info->ptMinTrackSize.x =
              static_cast<LONG>(std::lround(min_width_ * s)) + fx;
        }
        if (min_height_ > 0) {
          info->ptMinTrackSize.y =
              static_cast<LONG>(std::lround(min_height_ * s)) + fy;
        }
        if (min_width_ > 0 || min_height_ > 0) {
          // Never larger than the work area it is placed in (frame
          // included): Windows would otherwise grow a window fitted to a
          // small desktop past it.
          MONITORINFO wm{sizeof(wm)};
          if (::GetMonitorInfoW(
                  placing_monitor_
                      ? placing_monitor_
                      : ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                  &wm)) {
            const SIZE capped = CappedMinTrack(
                SIZE{info->ptMinTrackSize.x, info->ptMinTrackSize.y},
                wm.rcWork.right - wm.rcWork.left,
                wm.rcWork.bottom - wm.rcWork.top);
            info->ptMinTrackSize.x = capped.cx;
            info->ptMinTrackSize.y = capped.cy;
          }
        }
        if (max_width_ > 0 && max_height_ > 0) {
          // Never larger than the monitor's work area.
          const LONG max_w = static_cast<LONG>(std::lround(max_width_ * s));
          const LONG max_h = static_cast<LONG>(std::lround(max_height_ * s));
          MONITORINFO mi{sizeof(mi)};
          const bool work = ::GetMonitorInfoW(
              placing_monitor_
                  ? placing_monitor_
                  : ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
              &mi);
          const SIZE m = WidgetMaxTrack(
              max_w, max_h,
              work ? (mi.rcWork.right - mi.rcWork.left) - fx : max_w,
              work ? (mi.rcWork.bottom - mi.rcWork.top) - fy : max_h,
              frame_mode_ == FrameMode::kWidget ? aspect_ : 0);
          info->ptMaxTrackSize.x = m.cx + fx;
          info->ptMaxTrackSize.y = m.cy + fy;
          // A desktop smaller than the widget's minimum: the largest wins.
          info->ptMinTrackSize.x =
              (std::min)(info->ptMinTrackSize.x, info->ptMaxTrackSize.x);
          info->ptMinTrackSize.y =
              (std::min)(info->ptMinTrackSize.y, info->ptMaxTrackSize.y);
        }
        return 0;
      }
      case WM_DPICHANGED: {
        if (frame_mode_ != FrameMode::kWidget || aspect_ <= 0 ||
            max_width_ <= 0 || max_height_ <= 0) {
          break;
        }
        // Windows' suggested rect keeps the logical size, but nothing
        // keeps it within the new monitor (a popup gets no min/max track
        // clamp) or exactly in proportion: both are applied here.
        const RECT* suggested = reinterpret_cast<const RECT*>(lparam);
        const double s = LOWORD(wparam) / 96.0;
        const LONG max_w = static_cast<LONG>(std::lround(max_width_ * s));
        const LONG max_h = static_cast<LONG>(std::lround(max_height_ * s));
        MONITORINFO mi{sizeof(mi)};
        const bool work = ::GetMonitorInfoW(
            ::MonitorFromRect(suggested, MONITOR_DEFAULTTONEAREST), &mi);
        const SIZE max = WidgetMaxTrack(
            max_w, max_h, work ? mi.rcWork.right - mi.rcWork.left : max_w,
            work ? mi.rcWork.bottom - mi.rcWork.top : max_h, aspect_);
        const RECT r = DpiChangedWidgetRect(*suggested, aspect_, max);
        // The engine reads the new displays from this message too.
        if (flutter_controller_) {
          flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                        lparam);
        }
        ++placing_;
        ::SetWindowPos(hwnd, nullptr, r.left, r.top, r.right - r.left,
                       r.bottom - r.top, SWP_NOZORDER | SWP_NOACTIVATE);
        --placing_;
        return 0;
      }
      case WM_MOVING: {
        auto* r = reinterpret_cast<RECT*>(lparam);
        if (SnapNow()) {
          // Near a work area's edge: on it (the "snap to edges" setting). Only
          // the rect moves; Aero Snap follows the pointer and still
          // maximizes or tiles the dashboard.
          const std::vector<RECT> works = WorkAreas();
          *r = SnapToEdges(*r, VisibleInsets(*r), works.data(), works.size(),
                           static_cast<LONG>(std::lround(kSnapDistance *
                                                         Scale())));
        }
        if (frame_mode_ == FrameMode::kWidget) {
          // Dragged: never so far off the monitors that it cannot be
          // grabbed again (it has no taskbar button to recover it by).
          // A snapped place is on a work area already, so this keeps it.
          *r = KeepReachable(*r);
          last_moving_ = *r;
        }
        return TRUE;
      }
      case WM_SIZING: {
        if (frame_mode_ != FrameMode::kWidget || aspect_ <= 0) break;
        // Keep the widget's proportions: the dragged edge decides, never
        // past the largest size (WM_GETMINMAXINFO).
        auto* r = reinterpret_cast<RECT*>(lparam);
        MINMAXINFO info{};
        info.ptMaxTrackSize = {LONG_MAX, LONG_MAX};
        ::SendMessageW(hwnd, WM_GETMINMAXINFO, 0,
                       reinterpret_cast<LPARAM>(&info));
        const SIZE max{info.ptMaxTrackSize.x, info.ptMaxTrackSize.y};
        const SIZE min{info.ptMinTrackSize.x, info.ptMinTrackSize.y};
        if (SnapNow()) {
          // Solved on the final proportional size, whose card inset is
          // the one that ends on the edge.
          const std::vector<RECT> works = WorkAreas();
          *r = SnapWidgetResize(
              *r, wparam, aspect_, max, min, WidgetInsetRatio(), works.data(),
              works.size(),
              static_cast<LONG>(std::lround(kSnapDistance * Scale())));
        } else {
          *r = AspectSized(*r, wparam, aspect_, max);
        }
        return TRUE;
      }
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

  if (message == WM_DPICHANGED) {
    // The dashboard taking Windows' suggested rect for a new scale is not
    // a move of the user's.
    ++placing_;
    const LRESULT r = Win32Window::MessageHandler(hwnd, message, wparam, lparam);
    --placing_;
    return r;
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
