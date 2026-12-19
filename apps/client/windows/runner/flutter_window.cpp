#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <optional>
#include <windowsx.h>

#include "flutter/generated_plugin_registrant.h"

namespace {

std::wstring Utf16FromUtf8(const std::string &utf8) {
  if (utf8.empty())
    return std::wstring();
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                         utf8.data(),
                                         static_cast<int>(utf8.size()),
                                         nullptr, 0);
  if (length <= 0)
    return std::wstring();
  std::wstring utf16(length, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                      static_cast<int>(utf8.size()), utf16.data(), length);
  return utf16;
}

// A string argument of the "showTray" call, empty when absent.
std::wstring TrayText(const flutter::EncodableMap &map, const char *name) {
  const auto item = map.find(flutter::EncodableValue(name));
  if (item == map.end())
    return std::wstring();
  const auto value = std::get_if<std::string>(&item->second);
  return value ? Utf16FromUtf8(*value) : std::wstring();
}

} // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject &project,
                             WindowKind kind, bool start_hidden)
    : taskbar_identity_(kind), start_hidden_(start_hidden),
      project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }
  // Before the first Show(): the taskbar groups the window by these.
  taskbar_identity_.Apply(GetHandle());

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
  rdp_texture_ = std::make_unique<RdpTextureChannel>(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  geometry_channel_ = std::make_unique<WindowGeometryChannel>(
      flutter_controller_->engine()->messenger(), [this]() { return GetHandle(); },
      flutter_controller_->view()->GetNativeWindow());
  keyboard_capture_ = std::make_unique<KeyboardCapture>(
      flutter_controller_->engine()->messenger(), GetHandle(),
      flutter_controller_->view()->GetNativeWindow());
  touchpad_gestures_ = std::make_unique<TouchpadGestures>(
      flutter_controller_->engine()->messenger(), GetHandle());
  clipboard_bridge_ = std::make_unique<ClipboardBridge>(
      flutter_controller_->engine()->messenger(), GetHandle());
  file_drag_out_ = std::make_unique<FileDragOut>(
      flutter_controller_->engine()->messenger(), GetHandle(),
      flutter_controller_->view()->GetNativeWindow());
  chrome_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "atermius/window_chrome",
          &flutter::StandardMethodCodec::GetInstance());
  chrome_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto window = GetHandle();
        if (!window) {
          result->Error("window_unavailable", "Window is closed");
          return;
        }
        const auto &method = call.method_name();
        if (method == "enable") {
          SetCustomChrome(true);
          result->Success(ChromeState());
        } else if (method == "getState") {
          result->Success(ChromeState());
        } else if (method == "minimize") {
          ShowWindow(window, SW_MINIMIZE);
          result->Success();
        } else if (method == "toggleMaximize") {
          ShowWindow(window, IsZoomed(window) ? SW_RESTORE : SW_MAXIMIZE);
          result->Success();
        } else if (method == "setMaximizeButton") {
          // Absent or malformed values turn native hit testing off.
          int values[4] = {0, 0, 0, 0};
          const auto args = call.arguments();
          if (const auto map =
                  args ? std::get_if<flutter::EncodableMap>(args) : nullptr) {
            const char *const names[4] = {"rightInset", "top", "width",
                                          "height"};
            for (int i = 0; i < 4; i++) {
              const auto item = map->find(flutter::EncodableValue(names[i]));
              if (item != map->end()) {
                if (const auto value = std::get_if<int32_t>(&item->second))
                  values[i] = *value;
              }
            }
          }
          SetMaximizeButton(values[0], values[1], values[2], values[3]);
          result->Success();
        } else if (method == "close") {
          result->Success();
          PostMessage(window, WM_SYSCOMMAND, SC_CLOSE, 0);
        } else if (method == "enableCloseGuard") {
          const auto args = call.arguments();
          const auto map =
              args ? std::get_if<flutter::EncodableMap>(args) : nullptr;
          if (!map) {
            result->Error("invalid_arguments", "Expected enabled boolean");
            return;
          }
          const auto item = map->find(flutter::EncodableValue("enabled"));
          if (item == map->end() ||
              !std::holds_alternative<bool>(item->second)) {
            result->Error("invalid_arguments", "Expected enabled boolean");
            return;
          }
          close_guard_enabled_ = std::get<bool>(item->second);
          result->Success();
        } else if (method == "showTray") {
          const auto args = call.arguments();
          const auto map =
              args ? std::get_if<flutter::EncodableMap>(args) : nullptr;
          if (!map) {
            result->Error("invalid_arguments", "Expected tray texts");
            return;
          }
          if (!tray_icon_) {
            tray_icon_ = std::make_unique<TrayIcon>(
                window, [this](TrayIcon::Action action) {
                  if (chrome_channel_) {
                    chrome_channel_->InvokeMethod(
                        action == TrayIcon::Action::kOpen ? "trayOpen"
                                                          : "trayQuit",
                        nullptr);
                  }
                });
          }
          const bool shown = tray_icon_->Show(
              TrayText(*map, "tooltip"), TrayText(*map, "open"),
              TrayText(*map, "quit"), TrayText(*map, "noticeTitle"),
              TrayText(*map, "notice"));
          if (!shown)
            tray_icon_.reset();
          result->Success(flutter::EncodableValue(shown));
        } else if (method == "hideTray") {
          tray_icon_.reset();
          result->Success();
        } else if (method == "hide") {
          ShowWindow(window, SW_HIDE);
          result->Success();
        } else if (method == "show") {
          ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
          SetForegroundWindow(window);
          result->Success();
        } else if (method == "closeNow") {
          close_guard_enabled_ = false;
          result->Success();
          PostMessage(window, WM_CLOSE, 0, 0);
        } else if (method == "beginDrag") {
          POINT point{};
          GetCursorPos(&point);
          ReleaseCapture();
          result->Success();
          PostMessage(window, WM_NCLBUTTONDOWN, HTCAPTION,
                      MAKELPARAM(point.x, point.y));
        } else if (method == "showSystemMenu") {
          POINT point{};
          GetCursorPos(&point);
          HMENU menu = GetSystemMenu(window, FALSE);
          const bool zoomed = IsZoomed(window) != FALSE;
          EnableMenuItem(menu, SC_RESTORE,
                         MF_BYCOMMAND | (zoomed ? MF_ENABLED : MF_GRAYED));
          EnableMenuItem(menu, SC_MAXIMIZE,
                         MF_BYCOMMAND | (zoomed ? MF_GRAYED : MF_ENABLED));
          EnableMenuItem(menu, SC_SIZE,
                         MF_BYCOMMAND | (zoomed ? MF_GRAYED : MF_ENABLED));
          const UINT command =
              TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, point.x,
                             point.y, 0, window, nullptr);
          result->Success();
          if (command)
            PostMessage(window, WM_SYSCOMMAND, command, 0);
        } else {
          result->NotImplemented();
        }
      });

  // Started with the system (--background): the window stays hidden; Dart
  // calls "show", or "showTray" and keeps it hidden.
  if (!start_hidden_) {
    flutter_controller_->engine()->SetNextFrameCallback(
        [&]() { this->Show(); });
  }

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  rdp_texture_.reset();
  ReleaseWindowResources(GetHandle());
  tray_icon_.reset();
  geometry_channel_.reset();
  keyboard_capture_.reset();
  touchpad_gestures_.reset();
  clipboard_bridge_.reset();
  file_drag_out_.reset();
  chrome_channel_.reset();
  Win32Window::OnDestroy();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Before the Dart handshake, closing remains standard Windows behavior.
  // Once enabled, every close route (including Alt+F4 / SC_CLOSE) reaches Dart.
  if (message == WM_CLOSE && close_guard_enabled_ && chrome_channel_) {
    chrome_channel_->InvokeMethod("closeRequested", nullptr);
    return 0;
  }
  if (tray_icon_ && tray_icon_->HandleMessage(message, wparam, lparam)) {
    return 0;
  }
  if (message == WM_DESTROY) {
    ReleaseWindowResources(hwnd);
  } else if (keyboard_capture_) {
    // Forwarded keys, activation (capture follows foreground) and menu mode.
    if (const auto handled =
            keyboard_capture_->HandleMessage(message, wparam, lparam)) {
      return *handled;
    }
  }
  if (message == WM_DPICHANGED) {
    taskbar_identity_.UpdateIcons(hwnd, LOWORD(wparam));
  }
  if (clipboard_bridge_) clipboard_bridge_->HandleMessage(message, wparam);
  if (file_drag_out_) {
    // The OLE drag that "start" posted, run from this message loop.
    if (const auto handled =
            file_drag_out_->HandleMessage(message, wparam, lparam)) {
      return *handled;
    }
  }
  if (touchpad_gestures_ &&
      (message == WM_INPUT || message == WM_SETTINGCHANGE ||
       message == WM_INPUT_DEVICE_CHANGE || message == WM_ACTIVATE)) {
    // Observed only: three- and four-finger touchpad gestures for Dart.
    touchpad_gestures_->HandleMessage(message, wparam, lparam);
  }
  // Frame layout must be resolved before plugin handlers consume NC messages.
  if (custom_chrome_enabled() &&
      (message == WM_NCCALCSIZE || message == WM_NCACTIVATE ||
       message == WM_GETMINMAXINFO || message == WM_NCHITTEST)) {
    return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
  }
  if (message == WM_NCMOUSEMOVE || message == WM_NCMOUSELEAVE ||
      message == WM_NCLBUTTONDOWN || message == WM_NCLBUTTONUP ||
      message == WM_NCLBUTTONDBLCLK) {
    LRESULT handled = 0;
    if (HandleMaximizeButtonMessage(message, wparam, &handled))
      return handled;
  }
  if (message == WM_SIZE || message == WM_ACTIVATE ||
      message == WM_DPICHANGED || message == WM_SETTINGCHANGE ||
      message == WM_THEMECHANGED) {
    // Plugins may consume a message; the caption must still observe OS state.
    // DPI, non-client metric (SPI_SETNONCLIENTMETRICS) and theme changes
    // alter the native caption height that Flutter mirrors.
    UpdateWindowCorners();
    NotifyChromeState();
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
    if (flutter_controller_)
      flutter_controller_->engine()->ReloadSystemFonts();
    break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

flutter::EncodableValue FlutterWindow::ChromeState() {
  const auto window = GetHandle();
  flutter::EncodableMap state{
      {flutter::EncodableValue("enabled"),
       flutter::EncodableValue(custom_chrome_enabled())},
      {flutter::EncodableValue("maximized"),
       flutter::EncodableValue(window && IsZoomed(window) != FALSE)},
      {flutter::EncodableValue("minimized"),
       flutter::EncodableValue(window && IsIconic(window) != FALSE)},
      {flutter::EncodableValue("focused"),
       flutter::EncodableValue(window && GetForegroundWindow() == window)},
      {flutter::EncodableValue("maximizeHovered"),
       flutter::EncodableValue(maximize_hovered())},
      {flutter::EncodableValue("maximizePressed"),
       flutter::EncodableValue(maximize_pressed())},
  };
  // Lets Flutter draw the caption buttons the way this Windows draws its own
  // (rounded glyphs from Windows 11, build 22000). Omitted when unknown.
  static const int os_build = [] {
    using RtlGetVersionFn = LONG(WINAPI *)(OSVERSIONINFOW *);
    OSVERSIONINFOW version{};
    version.dwOSVersionInfoSize = sizeof(version);
    const HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    const auto get_version =
        ntdll ? reinterpret_cast<RtlGetVersionFn>(reinterpret_cast<void *>(
                    GetProcAddress(ntdll, "RtlGetVersion")))
              : nullptr;
    return get_version && get_version(&version) == 0
               ? static_cast<int>(version.dwBuildNumber)
               : 0;
  }();
  if (os_build > 0) {
    state[flutter::EncodableValue("osBuild")] =
        flutter::EncodableValue(os_build);
  }
  // Own-window system metric only; omitted when unavailable so Dart keeps its
  // fallback instead of receiving an invented height.
  const double caption_height = CaptionHeightLogical();
  if (caption_height > 0) {
    state[flutter::EncodableValue("captionHeight")] =
        flutter::EncodableValue(caption_height);
  }
  return flutter::EncodableValue(state);
}

void FlutterWindow::ReleaseWindowResources(HWND window) {
  // The notification-area icon belongs to this window's handle.
  tray_icon_.reset();
  // Forwarded keys are released to Dart while the engine can still hear it.
  if (keyboard_capture_) {
    keyboard_capture_->Shutdown();
  }
  if (window) {
    taskbar_identity_.Release(window);
  }
}

void FlutterWindow::OnMaximizeButtonState() { NotifyChromeState(); }

void FlutterWindow::NotifyChromeState() {
  if (chrome_channel_) {
    chrome_channel_->InvokeMethod(
        "stateChanged",
        std::make_unique<flutter::EncodableValue>(ChromeState()));
  }
}
