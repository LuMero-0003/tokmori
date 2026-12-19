#include "popup_menu.h"

#include <flutter_windows.h>

#include <algorithm>
#include <cmath>
#include <memory>

namespace Gdiplus {
using std::max;
using std::min;
}  // namespace Gdiplus
#include <gdiplus.h>

#include "debug_hooks.h"
#include "popup_fit.h"
#include "popup_nav.h"

namespace {

constexpr wchar_t kMenuClassName[] = L"TOKMORI_POPUP_MENU";
constexpr UINT_PTR kFadeTimer = 1;
constexpr UINT kFadeStepMs = 16;
constexpr double kFadeMs = 120.0;  // Motion.fast

// Logical sizes (scaled by the monitor's DPI): about 0.8 of the first
// design, but the text no smaller than the system menu's (12 px).
constexpr float kShadow = kPopupShadow;  // room for the shadow
constexpr float kPad = kPopupPad;  // card padding (row heights: popup_fit.h)
constexpr float kDetailSize = 12.0f;  // px
// The items' weight (Malgun Gothic's regular face draws thin here), in the
// secondary colour and a little smaller than the items.
constexpr Gdiplus::FontStyle kDetailStyle = Gdiplus::FontStyleBold;
constexpr float kHeaderInset = 10.0f;
constexpr float kIconCol = 27.0f;
constexpr float kCheckCol = 24.0f;
constexpr float kRadius = 10.0f;
constexpr float kItemRadius = 6.0f;
constexpr float kMinWidth = 152.0f;
constexpr float kLabelSize = 12.5f;  // px
constexpr float kIconSize = 12.0f;   // px

struct MenuState {
  HWND hwnd = nullptr;
  HWND owner = nullptr;
  std::vector<PopupMenuItem> items;
  PopupMenuTheme theme;
  std::function<void(int)> done;
  double scale = 1.0;
  int width = 0;   // whole layered window, physical
  int height = 0;
  std::vector<RECT> item_rects;  // physical, window coordinates
  int hover = -1;
  bool animate = true;
  ULONGLONG fade_start = 0;
  BYTE alpha = 255;
  bool tracking = false;
};

std::unique_ptr<MenuState> g_menu;
ULONG_PTR g_gdiplus_token = 0;

void EnsureGdiplus() {
  if (g_gdiplus_token) return;
  Gdiplus::GdiplusStartupInput input;
  Gdiplus::GdiplusStartup(&g_gdiplus_token, &input, nullptr);
}

Gdiplus::Color ToColor(unsigned int argb) {
  return Gdiplus::Color(static_cast<BYTE>(argb >> 24),
                        static_cast<BYTE>(argb >> 16),
                        static_cast<BYTE>(argb >> 8), static_cast<BYTE>(argb));
}

void AddRoundRect(Gdiplus::GraphicsPath& path, Gdiplus::RectF r, float rad) {
  const float d = std::min(rad * 2, std::min(r.Width, r.Height));
  path.AddArc(r.X, r.Y, d, d, 180, 90);
  path.AddArc(r.X + r.Width - d, r.Y, d, d, 270, 90);
  path.AddArc(r.X + r.Width - d, r.Y + r.Height - d, d, d, 0, 90);
  path.AddArc(r.X, r.Y + r.Height - d, d, d, 90, 90);
  path.CloseFigure();
}

std::unique_ptr<Gdiplus::FontFamily> IconFamily() {
  for (const wchar_t* name : {L"Segoe Fluent Icons", L"Segoe MDL2 Assets"}) {
    auto f = std::make_unique<Gdiplus::FontFamily>(name);
    if (f->IsAvailable()) return f;
  }
  return nullptr;
}

std::unique_ptr<Gdiplus::FontFamily> LabelFamily() {
  for (const wchar_t* name : {L"Malgun Gothic", L"Segoe UI"}) {
    auto f = std::make_unique<Gdiplus::FontFamily>(name);
    if (f->IsAvailable()) return f;
  }
  return std::unique_ptr<Gdiplus::FontFamily>(
      Gdiplus::FontFamily::GenericSansSerif()->Clone());
}

// Lays the items out and sizes the window for the current scale.
void Layout(MenuState& m) {
  const float s = static_cast<float>(m.scale);
  auto family = LabelFamily();
  Gdiplus::Font font(family.get(), kLabelSize * s, Gdiplus::FontStyleBold,
                     Gdiplus::UnitPixel);
  HDC screen = ::GetDC(nullptr);
  float label_w = 0;
  {
    Gdiplus::Graphics g(screen);
    Gdiplus::Font detail(family.get(), kDetailSize * s, kDetailStyle,
                         Gdiplus::UnitPixel);
    for (const auto& it : m.items) {
      if (it.separator) continue;
      Gdiplus::RectF box;
      g.MeasureString(it.label.c_str(), -1, it.header == 2 ? &detail : &font,
                      Gdiplus::PointF(0, 0), &box);
      // A header spans the row less an inset on each side, not the
      // icon and check columns.
      const float w = it.header ? box.Width + kHeaderInset * s * 2 -
                                      kIconCol * s - kCheckCol * s
                                : box.Width;
      label_w = std::max(label_w, w);
    }
  }
  ::ReleaseDC(nullptr, screen);
  const float card_w =
      std::max(kMinWidth * s, kPad * s * 2 + kIconCol * s + label_w +
                                   kCheckCol * s + 5 * s);
  const float margin = static_cast<float>(PopupShadowMargin(m.scale));
  float y = margin + kPad * s;
  m.item_rects.clear();
  for (const auto& it : m.items) {
    const float h = PopupRowHeight(it) * s;
    RECT r{static_cast<LONG>(std::lround(margin + kPad * s)),
           static_cast<LONG>(std::lround(y)),
           static_cast<LONG>(std::lround(margin + card_w - kPad * s)),
           static_cast<LONG>(std::lround(y + h))};
    m.item_rects.push_back(r);
    y += h;
  }
  m.width = static_cast<int>(std::ceil(card_w)) + 2 * static_cast<int>(margin);
  m.height =
      static_cast<int>(std::ceil(y + kPad * s)) + static_cast<int>(margin);
}

// Draws the menu into its layered window. False when that failed (no
// bitmap, or Windows refused the update): nothing new is on screen.
bool Render(MenuState& m) {
  if (PopupFailDebug(L"render")) return false;
  const float s = static_cast<float>(m.scale);
  BITMAPINFO bi{};
  bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bi.bmiHeader.biWidth = m.width;
  bi.bmiHeader.biHeight = -m.height;
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HDC screen = ::GetDC(nullptr);
  HDC mem = ::CreateCompatibleDC(screen);
  HBITMAP dib =
      ::CreateDIBSection(screen, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!dib || !bits) {
    if (dib) ::DeleteObject(dib);
    ::DeleteDC(mem);
    ::ReleaseDC(nullptr, screen);
    return false;
  }
  HGDIOBJ old = ::SelectObject(mem, dib);
  {
    Gdiplus::Bitmap canvas(m.width, m.height, m.width * 4,
                           PixelFormat32bppPARGB, static_cast<BYTE*>(bits));
    Gdiplus::Graphics g(&canvas);
    g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    g.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHalf);
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
    g.Clear(Gdiplus::Color(0, 0, 0, 0));

    // On whole physical pixels, so its straight edges stay sharp.
    const RECT cr = PopupCardRect(m.width, m.height, m.scale);
    const Gdiplus::RectF card(static_cast<float>(cr.left),
                              static_cast<float>(cr.top),
                              static_cast<float>(cr.right - cr.left),
                              static_cast<float>(cr.bottom - cr.top));
    const float hairline = PopupHairline(m.scale);
    // Soft shadow, offset (0, 4): stacked rounded rects fading outwards.
    const int layers = 10;
    const unsigned int base_alpha = m.theme.shadow >> 24;
    for (int i = layers; i >= 1; --i) {
      const float grow = (kShadow - 2) * s * i / layers;
      Gdiplus::RectF r(card.X - grow, card.Y - grow + 4 * s,
                       card.Width + grow * 2, card.Height + grow * 2);
      Gdiplus::GraphicsPath p;
      AddRoundRect(p, r, kRadius * s + grow);
      const double t = 1.0 - static_cast<double>(i) / (layers + 1);
      const BYTE a = static_cast<BYTE>(
          std::min(255.0, base_alpha * 2.2 * t * t / layers * 3));
      Gdiplus::SolidBrush b(Gdiplus::Color(a, (m.theme.shadow >> 16) & 0xFF,
                                           (m.theme.shadow >> 8) & 0xFF,
                                           m.theme.shadow & 0xFF));
      g.FillPath(&b, &p);
    }
    Gdiplus::GraphicsPath card_path;
    AddRoundRect(card_path, card, kRadius * s);
    Gdiplus::SolidBrush bg(ToColor(m.theme.background));
    g.FillPath(&bg, &card_path);
    // The border inside the card's edge, covering whole pixels.
    Gdiplus::Pen border(ToColor(m.theme.border), hairline);
    Gdiplus::GraphicsPath border_path;
    AddRoundRect(border_path,
                 Gdiplus::RectF(card.X + hairline / 2, card.Y + hairline / 2,
                                card.Width - hairline, card.Height - hairline),
                 kRadius * s - hairline / 2);
    g.DrawPath(&border, &border_path);

    auto label_family = LabelFamily();
    auto icon_family = IconFamily();
    Gdiplus::Font label_font(label_family.get(), kLabelSize * s,
                             Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
    Gdiplus::Font detail_font(label_family.get(), kDetailSize * s,
                              kDetailStyle, Gdiplus::UnitPixel);
    std::unique_ptr<Gdiplus::Font> icon_font;
    if (icon_family) {
      icon_font = std::make_unique<Gdiplus::Font>(
          icon_family.get(), kIconSize * s, Gdiplus::FontStyleRegular,
          Gdiplus::UnitPixel);
    }
    Gdiplus::StringFormat center;
    center.SetAlignment(Gdiplus::StringAlignmentCenter);
    center.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    Gdiplus::StringFormat left;
    left.SetAlignment(Gdiplus::StringAlignmentNear);
    left.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    left.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
    Gdiplus::SolidBrush text(ToColor(m.theme.text));
    Gdiplus::SolidBrush muted(ToColor(m.theme.muted));
    Gdiplus::SolidBrush accent(ToColor(m.theme.accent));
    Gdiplus::SolidBrush hover(ToColor(m.theme.hover));
    Gdiplus::Pen divider(ToColor(m.theme.border), hairline);

    for (size_t i = 0; i < m.items.size(); ++i) {
      const auto& it = m.items[i];
      const RECT& rr = m.item_rects[i];
      const Gdiplus::RectF r(static_cast<float>(rr.left),
                             static_cast<float>(rr.top),
                             static_cast<float>(rr.right - rr.left),
                             static_cast<float>(rr.bottom - rr.top));
      if (it.separator) {
        const float y = PopupHairlineCentre(r.Y + r.Height / 2, hairline);
        g.DrawLine(&divider, r.X + 6 * s, y, r.X + r.Width - 6 * s, y);
        continue;
      }
      if (it.header) {
        g.DrawString(it.label.c_str(), -1,
                     it.header == 1 ? &label_font : &detail_font,
                     Gdiplus::RectF(r.X + kHeaderInset * s, r.Y,
                                    r.Width - kHeaderInset * s * 2, r.Height),
                     &left, it.header == 1 ? &text : &muted);
        continue;
      }
      if (static_cast<int>(i) == m.hover) {
        Gdiplus::GraphicsPath hp;
        AddRoundRect(hp, r, kItemRadius * s);
        g.FillPath(&hover, &hp);
      }
      if (it.icon && icon_font) {
        const wchar_t glyph[2] = {it.icon, 0};
        g.DrawString(glyph, 1, icon_font.get(),
                     Gdiplus::RectF(r.X, r.Y, kIconCol * s, r.Height), &center,
                     it.checked && !it.disabled ? &accent : &muted);
      }
      g.DrawString(it.label.c_str(), -1, &label_font,
                   Gdiplus::RectF(r.X + kIconCol * s, r.Y,
                                  r.Width - kIconCol * s - kCheckCol * s,
                                  r.Height),
                   &left, it.disabled ? &muted : &text);
      if (it.checked && icon_font) {
        const wchar_t check[2] = {0xE73E, 0};  // CheckMark
        g.DrawString(check, 1, icon_font.get(),
                     Gdiplus::RectF(r.X + r.Width - kCheckCol * s, r.Y,
                                    kCheckCol * s, r.Height),
                     &center, &accent);
      }
    }
  }
  POINT src{0, 0};
  SIZE size{m.width, m.height};
  BLENDFUNCTION blend{AC_SRC_OVER, 0, m.alpha, AC_SRC_ALPHA};
  const bool shown = ::UpdateLayeredWindow(m.hwnd, screen, nullptr, &size,
                                          mem, &src, 0, &blend,
                                          ULW_ALPHA) != FALSE;
  ::SelectObject(mem, old);
  ::DeleteObject(dib);
  ::DeleteDC(mem);
  ::ReleaseDC(nullptr, screen);
  return shown;
}

void Finish(int id) {
  if (!g_menu) return;
  std::unique_ptr<MenuState> m = std::move(g_menu);
  HWND hwnd = m->hwnd;
  m->hwnd = nullptr;
  if (hwnd) {
    ::KillTimer(hwnd, kFadeTimer);
    ::DestroyWindow(hwnd);
  }
  if (m->done) m->done(id);
}

int ItemAt(const MenuState& m, POINT p) {
  for (size_t i = 0; i < m.item_rects.size(); ++i) {
    if (!m.items[i].separator && !m.items[i].disabled && !m.items[i].header &&
        ::PtInRect(&m.item_rects[i], p)) {
      return static_cast<int>(i);
    }
  }
  return -1;
}

std::vector<bool> Selectable(const MenuState& m) {
  std::vector<bool> out;
  out.reserve(m.items.size());
  for (const auto& it : m.items) {
    out.push_back(!it.separator && !it.disabled && !it.header);
  }
  return out;
}

// Draws the menu again; one that cannot be drawn any more (an invisible
// window nobody could dismiss) ends as not shown, so the caller can fall
// back to the system menu. False then: |m| is gone.
bool Redraw(MenuState& m) {
  if (Render(m)) return true;
  Finish(kPopupNotShown);
  return false;
}

void MoveHover(MenuState& m, int dir) {
  // -1 (no hover) when nothing can be chosen.
  m.hover = NextSelectable(Selectable(m), m.hover, dir);
  Redraw(m);
}

LRESULT CALLBACK MenuProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  MenuState* m = g_menu && g_menu->hwnd == hwnd ? g_menu.get() : nullptr;
  if (!m) return ::DefWindowProcW(hwnd, msg, wp, lp);
  switch (msg) {
    case WM_MOUSEMOVE: {
      if (!m->tracking) {
        TRACKMOUSEEVENT t{sizeof(t), TME_LEAVE, hwnd, 0};
        ::TrackMouseEvent(&t);
        m->tracking = true;
      }
      const POINT p{static_cast<short>(LOWORD(lp)),
                    static_cast<short>(HIWORD(lp))};
      const int i = ItemAt(*m, p);
      if (i != m->hover) {
        m->hover = i;
        Redraw(*m);
      }
      return 0;
    }
    case WM_MOUSELEAVE:
      m->tracking = false;
      if (m->hover != -1) {
        m->hover = -1;
        Redraw(*m);
      }
      return 0;
    case WM_LBUTTONUP: {
      const POINT p{static_cast<short>(LOWORD(lp)),
                    static_cast<short>(HIWORD(lp))};
      const int i = ItemAt(*m, p);
      if (i >= 0) Finish(m->items[i].id);
      return 0;
    }
    case WM_LBUTTONDOWN:
    case WM_RBUTTONDOWN: {
      const POINT p{static_cast<short>(LOWORD(lp)),
                    static_cast<short>(HIWORD(lp))};
      // The shadow margin is outside the menu: a click there dismisses.
      if (ItemAt(*m, p) < 0) {
        const RECT card = PopupCardRect(m->width, m->height, m->scale);
        if (!::PtInRect(&card, p)) Finish(-1);
      }
      return 0;
    }
    case WM_KEYDOWN:
      switch (wp) {
        case VK_ESCAPE:
          Finish(-1);
          return 0;
        case VK_DOWN:
          MoveHover(*m, 1);
          return 0;
        case VK_UP:
          MoveHover(*m, -1);
          return 0;
        case VK_RETURN:
        case VK_SPACE:
          if (CanChoose(Selectable(*m), m->hover)) {
            Finish(m->items[m->hover].id);
          }
          return 0;
      }
      break;
    case WM_ACTIVATE:
      // A click anywhere else takes the activation away: dismissed.
      if (LOWORD(wp) == WA_INACTIVE && !SyntheticInputDebug()) {
        ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
      }
      return 0;
    case WM_ACTIVATEAPP:
      // Alt+Tab or a click in another program.
      if (!wp && !SyntheticInputDebug()) ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
      return 0;
    case WM_CANCELMODE:
      // The system cancels modes (a dialog, the lock screen, ...).
      Finish(-1);
      return 0;
    case WM_CLOSE:
      Finish(-1);
      return 0;
    case WM_DESTROY:
      // Destroyed by someone else (the owner went away): still answer the
      // pending call exactly once. Finish clears g_menu before it destroys
      // the window itself, so this does nothing then.
      if (m) Finish(-1);
      return 0;
    case WM_TIMER:
      if (wp == kFadeTimer) {
        const double t = std::min(
            1.0, (::GetTickCount64() - m->fade_start) / kFadeMs);
        const double eased = 1 - std::pow(1 - t, 3);  // easeOutCubic
        m->alpha = static_cast<BYTE>(std::lround(255 * eased));
        if (!Redraw(*m)) return 0;
        if (t >= 1.0) ::KillTimer(hwnd, kFadeTimer);
        return 0;
      }
      break;
    case WM_MOUSEACTIVATE:
      return MA_ACTIVATE;
  }
  return ::DefWindowProcW(hwnd, msg, wp, lp);
}

void RegisterMenuClass() {
  static bool registered = false;
  if (registered) return;
  WNDCLASSW wc{};
  wc.lpfnWndProc = MenuProc;
  wc.hInstance = ::GetModuleHandleW(nullptr);
  wc.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
  wc.lpszClassName = kMenuClassName;
  ::RegisterClassW(&wc);
  registered = true;
}

}  // namespace

void ClosePopupMenu() { Finish(-1); }

void ShowPopupMenu(HWND owner, POINT at, std::vector<PopupMenuItem> items,
                   PopupMenuTheme theme, bool animate, PopupAnchor anchor,
                   std::function<void(int)> done) {
  Finish(-1);
  EnsureGdiplus();
  RegisterMenuClass();
  auto m = std::make_unique<MenuState>();
  m->owner = owner;
  m->items = std::move(items);
  m->theme = theme;
  m->done = std::move(done);
  m->animate = animate;
  HMONITOR monitor = ::MonitorFromPoint(at, MONITOR_DEFAULTTONEAREST);
  m->scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
  MONITORINFO mi{sizeof(mi)};
  ::GetMonitorInfoW(monitor, &mi);
  // A menu taller than the work area would lose its bottom commands.
  auto fit = FitPopupItems(
      m->items, m->scale,
      PopupFailDebug(L"tall") ? 100 : mi.rcWork.bottom - mi.rcWork.top);
  if (!fit) {
    if (m->done) m->done(kPopupNotShown);
    return;
  }
  m->items = std::move(*fit);
  Layout(*m);

  const int shadow = PopupShadowMargin(m->scale);
  const POINT pos =
      PlacePopup(at, m->width, m->height, shadow, mi.rcWork, anchor);
  const int x = pos.x;
  const int y = pos.y;

  HWND hwnd = ::CreateWindowExW(
      WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_TOPMOST, kMenuClassName,
      L"", WS_POPUP, x, y, m->width, m->height, owner, nullptr,
      ::GetModuleHandleW(nullptr), nullptr);
  if (!hwnd) {
    if (m->done) m->done(kPopupNotShown);
    return;
  }
  m->hwnd = hwnd;
  m->alpha = animate ? 0 : 255;
  g_menu = std::move(m);
  // The first frame is in place before the window is shown: no flash. A
  // window that cannot be drawn is not shown at all.
  if (!Redraw(*g_menu)) return;
  ::ShowWindow(hwnd, SW_SHOW);
  ::SetForegroundWindow(hwnd);
  ::SetFocus(hwnd);
  // Windows may refuse the activation (another program took the
  // foreground meanwhile). An inactive menu would never see the click
  // outside or Esc that dismisses it, so it is not left on screen.
  if (::GetForegroundWindow() != hwnd && !SyntheticInputDebug()) {
    Finish(kPopupNotShown);
    return;
  }
  if (animate && g_menu && g_menu->hwnd == hwnd) {
    g_menu->fade_start = ::GetTickCount64();
    if (PopupFailDebug(L"timer") ||
        !::SetTimer(hwnd, kFadeTimer, kFadeStepMs, nullptr)) {
      // No fade: drawn fully opaque at once rather than left invisible.
      g_menu->alpha = 255;
      Redraw(*g_menu);
    }
  }
}
