// Link with the runner's win32_window.cpp, flutter_windows.dll.lib, dwmapi,
// comctl32, user32, gdi32 and advapi32. Run on an isolated Windows desktop.
#include "win32_window.h"

#include <cstdio>
#include <vector>

namespace {

// Stand in for Flutter and its plugins. A distinctive return value lets the
// probe distinguish a suppressed paint from one forwarded to the host.
class ProbeWindow final : public Win32Window {
 public:
  UINT watch = 0;
  // Whether a title or icon change reached the default handler while the
  // window could still be painted.
  bool painted_visible = false;
  // System commands the window received. They are not run while recorded.
  bool record_commands = false;
  std::vector<WPARAM> commands;
  static constexpr LRESULT kForwarded = 42;

 protected:
  LRESULT MessageHandler(HWND hwnd, UINT message, WPARAM wparam,
                         LPARAM lparam) noexcept override {
    if (message == WM_SETTEXT || message == WM_SETICON)
      painted_visible = painted_visible || IsWindowVisible(hwnd);
    if (watch && message == watch) return kForwarded;
    if (record_commands && message == WM_SYSCOMMAND) {
      commands.push_back(wparam);
      return 0;
    }
    return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
  }
};

int failures = 0;
void Check(bool passed, const char* name) {
  if (passed) return;
  std::fprintf(stderr, "FAIL %s\n", name);
  ++failures;
}

void CheckPaint(ProbeWindow& window, bool custom) {
  for (const UINT message : {WM_NCPAINT, 0xAE, 0xAF}) {
    window.watch = message;
    const auto result = SendMessage(window.GetHandle(), message, 1, 0);
    window.watch = 0;
    Check(result == (custom ? 0 : ProbeWindow::kForwarded),
          custom ? "native frame paint reached host" : "native fallback blocked");
  }
}

}  // namespace

int main() {
  ProbeWindow window;
  if (!window.Create(L"Frame probe", {10, 10}, {640, 400})) return 2;
  const HWND hwnd = window.GetHandle();
  window.SetCustomChrome(true);
  Check(!window.custom_chrome_enabled(), "fallback without a child");
  CheckPaint(window, false);
  const HWND child = CreateWindowW(L"STATIC", L"", WS_CHILD | WS_VISIBLE,
                                   0, 0, 1, 1, hwnd, nullptr,
                                   GetModuleHandle(nullptr), nullptr);
  if (!child) return 3;
  window.SetChildContent(child);
  window.SetCustomChrome(true);
  Check(window.custom_chrome_enabled(), "custom frame enabled");
  window.Show();
  for (int state : {SW_RESTORE, SW_MAXIMIZE, SW_MINIMIZE, SW_RESTORE}) {
    ShowWindow(hwnd, state);
    CheckPaint(window, true);
    Check(SendMessage(hwnd, WM_NCACTIVATE, FALSE, 0) != 0, "deactivation");
    SendMessage(hwnd, WM_NCACTIVATE, TRUE, 0);
    CheckPaint(window, true);
  }
  // Title and icon changes must not let the default handler draw a caption.
  if (IsZoomed(hwnd)) ShowWindow(hwnd, SW_RESTORE);
  Check(IsWindowVisible(hwnd), "window visible before title change");
  window.painted_visible = false;
  SetWindowTextW(hwnd, L"Frame probe 2");
  SendMessage(hwnd, WM_SETICON, ICON_SMALL, 0);
  Check(!window.painted_visible, "title or icon change painted natively");
  Check(IsWindowVisible(hwnd), "window visible after title change");
  wchar_t title[32]{};
  GetWindowTextW(hwnd, title, 32);
  Check(lstrcmpW(title, L"Frame probe 2") == 0, "title updated");
  Check(SendMessage(hwnd, WM_SETCURSOR, reinterpret_cast<WPARAM>(hwnd),
                    MAKELPARAM(HTTOPLEFT, WM_MOUSEMOVE)) == TRUE,
        "resize cursor set without the default handler");
  // Restoring a minimized maximized window brings it back maximized.
  if (IsZoomed(hwnd)) ShowWindow(hwnd, SW_RESTORE);
  SetFocus(nullptr);
  SendMessage(hwnd, WM_ACTIVATE, WA_INACTIVE, 0);
  Check(GetFocus() != child, "inactive window must not reclaim focus");
  SendMessage(hwnd, WM_ACTIVATE, MAKEWPARAM(WA_ACTIVE, 1), 0);
  Check(GetFocus() != child, "minimized window must not reclaim focus");
  SendMessage(hwnd, WM_ACTIVATE, WA_ACTIVE, 0);
  Check(GetFocus() == child, "active window restores child focus");
  RECT rect{};
  GetWindowRect(hwnd, &rect);
  Check(SendMessage(hwnd, WM_NCHITTEST, 0,
                    MAKELPARAM(rect.left, rect.top)) == HTTOPLEFT,
        "resize hit testing");
  // A press on the caption or an edge becomes the matching system command. The
  // default handler can paint the native caption before it sends the same.
  window.record_commands = true;
  for (WPARAM hit = HTLEFT; hit <= HTBOTTOMRIGHT; ++hit)
    SendMessage(hwnd, WM_NCLBUTTONDOWN, hit, MAKELPARAM(rect.left, rect.top));
  SendMessage(hwnd, WM_NCLBUTTONDOWN, HTCAPTION,
              MAKELPARAM(rect.left + 200, rect.top + 20));
  const std::vector<WPARAM> expected{
      SC_SIZE | WMSZ_LEFT,       SC_SIZE | WMSZ_RIGHT,
      SC_SIZE | WMSZ_TOP,        SC_SIZE | WMSZ_TOPLEFT,
      SC_SIZE | WMSZ_TOPRIGHT,   SC_SIZE | WMSZ_BOTTOM,
      SC_SIZE | WMSZ_BOTTOMLEFT, SC_SIZE | WMSZ_BOTTOMRIGHT,
      SC_MOVE | HTCAPTION};
  Check(window.commands == expected, "caption and edge presses");
  window.record_commands = false;
  window.SetMaximizeButton(40, 0, 40, 40);
  Check(SendMessage(hwnd, WM_NCHITTEST, 0,
                    MAKELPARAM(rect.right - 60, rect.top + 24)) == HTMAXBUTTON,
        "maximize hit testing");
  Check(GetSystemMenu(hwnd, FALSE) != nullptr, "system menu");
  window.SetCustomChrome(false);
  CheckPaint(window, false);
  window.painted_visible = false;
  SetWindowTextW(hwnd, L"Frame probe");
  Check(window.painted_visible, "native frame keeps default title paint");
  std::printf("Windows frame probe: %d failures\n", failures);
  return failures ? 1 : 0;
}
