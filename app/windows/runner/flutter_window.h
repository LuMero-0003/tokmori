#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <array>
#include <memory>
#include <optional>
#include <vector>

#include "display_geometry.h"
#include "edge_snap.h"
#include "frame_gate.h"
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

  // Window frame owned by the runner (see FrameMode). Dart picks the mode
  // with "setFrame"; nothing else changes styles or DWM attributes.
  enum class FrameMode { kNone, kDashboard, kWidget };
  void ApplyFrame(const flutter::EncodableMap& args);

  // What is under |screen| (physical): HTCAPTION over the dashboard's
  // drag area, resize edges, HTCLIENT for Flutter, or HTNOWHERE to let
  // Windows decide (the dashboard's left/right/bottom frame).
  LRESULT HitTest(POINT screen);
  // The widget at [r] moved back so enough of its card stays on a
  // monitor (KeepWidgetReachable).
  RECT KeepReachable(RECT r);
  // The monitors now (EnumDisplayMonitors at call time, never cached);
  // false, with [out] empty, when they cannot all be read or are not a
  // desktop to place against (UsableMonitors).
  static bool Monitors(std::vector<MonitorShot>* out);
  // The monitors' work areas (screen px).
  static std::vector<RECT> WorkAreas();
  // Between the window rect [r] and the visible edges: the dashboard's
  // invisible resize borders, the widget's card inset.
  EdgeInsets VisibleInsets(RECT r);
  // The insets a window with a visible rect [visible_w] px wide has at
  // [dpi] (the destination of a placement).
  EdgeInsets InsetsAt(UINT dpi, LONG visible_w);
  // The window's visible rect: the widget's card, the dashboard without
  // its invisible borders (screen px).
  RECT VisibleRect();
  // The monitors and the window, read together, for Dart ("geometry").
  flutter::EncodableValue Geometry();
  // Places the window so that its visible rect is [visible], with the
  // insets of the monitor it lands on; whether it got there (the target
  // still on a work area, Windows took it, no drag under way), with the
  // visible rect it has in [got].
  bool PlaceVisible(RECT visible, RECT* got);
  // Whether the monitors differ from the last ones seen, or cannot be
  // read; Dart is told ("displayChanged"). Readable ones become the last
  // ones seen.
  bool DisplaysChanged();
  // Tells Dart the user placed the window ("userPlaced"), with the
  // monitors and the window as they are now; [moved]: it moved at all.
  void ReportUserPlaced(bool moved);
  // Brings a shown dashboard on no work area at all fully inside the
  // nearest one (Windows' to arrange when maximized, minimized or
  // snapped).
  void KeepDashboardInside();
  // Whether Windows arranges the window: minimized, maximized, snapped.
  bool Managed();
  // The widget's card inset per window width.
  double WidgetInsetRatio() const;
  // Either Windows key is held (a keyboard move of the window).
  static bool WinKeyDown();
  // Whether a drag or resize now sticks to the screens' edges: on in the
  // settings and Alt not held.
  bool SnapNow() const;
  // Starts pat [index] of the petting sound; false when the file is
  // missing or cannot be played.
  bool PlayPetSound(int index);

  // The pat sounds, read on first use and kept while the app runs.
  std::array<std::vector<char>, 6> pet_sounds_;

  // The Flutter view passes resize edges and the caption drag area through
  // to this window (HTTRANSPARENT), so Windows does the moving/sizing.
  static LRESULT CALLBACK ChildSubclassProc(HWND hwnd, UINT message,
                                            WPARAM wparam, LPARAM lparam,
                                            UINT_PTR id, DWORD_PTR data);

  double Scale();

  // Frames (see FrameGate). Every frame request gets a generation that the
  // engine's callback posts back (kFrameDrawnMessage, WPARAM); a
  // "waitForFrame" result is answered by a frame of its generation or
  // newer. A window shown (WM_SHOWWINDOW, whoever showed it) before its
  // latest requested frame was drawn, e.g. while the display was off, is
  // repainted when that frame comes, and every window when a display
  // comes on, so it never stays blank.
  FrameGate::Gen RequestFrameCallback();
  void OnFrameDrawn(FrameGate::Gen gen);
  void Repaint();
  FrameGate frame_gate_;
  struct FrameWaiter {
    FrameGate::Gen gen;
    std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  };
  std::vector<FrameWaiter> frame_waiters_;
  HPOWERNOTIFY display_notify_ = nullptr;

  FrameMode frame_mode_ = FrameMode::kNone;
  // Dashboard caption: height from the top and the width of the button
  // group at its right end that stays clickable (logical px).
  double caption_height_ = 0;
  double caption_left_inset_ = 0;
  double caption_right_inset_ = 0;
  // Dashboard maximize button (logical px: distance of its right edge from
  // the window's right edge, top, width, height); maxbtn_width_ 0 = none. Windows
  // 11 shows its Snap Layouts flyout over HTMAXBUTTON, so the runner owns
  // this button's mouse input and tells Dart how to draw it.
  double maxbtn_right_ = 0, maxbtn_top_ = 0, maxbtn_width_ = 0, maxbtn_height_ = 0;
  enum class ButtonState { kNone, kHover, kPressed };
  ButtonState max_state_ = ButtonState::kNone;
  void SetMaxButtonState(ButtonState state);
  // Widget: edges grab for resizing unless locked.
  bool widget_resizable_ = false;
  // Dragging (both modes) and resizing the widget stick to the edges of
  // the work areas (the "snap to edges" setting).
  bool snap_edges_ = true;
  // The widget's card at its design width (see widget_hit.h).
  double shape_width_ = 0, shape_inset_ = 0, shape_radius_ = 0;
  // Width / height kept while the widget is resized; 0 = free.
  double aspect_ = 0;
  // Track size limits, logical px; 0 = none.
  double min_width_ = 0, min_height_ = 0, max_width_ = 0, max_height_ = 0;
  HWND child_ = nullptr;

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
  // Last maximized state sent to Dart ("maximizedChanged").
  bool maximized_ = false;
  // Inside a move or resize loop (WM_ENTERSIZEMOVE..WM_EXITSIZEMOVE): a
  // DPI change then is the user's drag onto another monitor, not a change
  // of the displays.
  bool in_size_move_ = false;
  // The widget's rect as the last WM_MOVING of a move loop left it.
  std::optional<RECT> last_moving_;
  // The window moved or resized within that loop (not by us): the user
  // placed it.
  bool loop_moved_ = false;
  // A move with the Windows key held is being reported once it settles.
  bool key_move_ = false;
  // Minimized, maximized or snapped when last seen: Dart is told when it
  // is normal again ("windowNormal").
  bool was_managed_ = false;
  // Inside a placement of our own (PlaceVisible, the reach check, the
  // DPI clamp, a placement sync): never reported as the user's.
  int placing_ = 0;
  // The monitor a placement goes to, for its minimum size.
  HMONITOR placing_monitor_ = nullptr;
  // The monitors as last seen (DisplaysChanged).
  std::vector<MonitorShot> last_monitors_;
  // The dashboard's invisible borders, last measured while it was shown,
  // at [dash_insets_dpi_]; 0: never measured.
  EdgeInsets dash_insets_{};
  UINT dash_insets_dpi_ = 0;
  // The visible rect a hidden dashboard was placed at with estimated
  // insets: made exact once it is shown and they can be measured.
  std::optional<RECT> settle_visible_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
