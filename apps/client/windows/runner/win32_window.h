#ifndef RUNNER_WIN32_WINDOW_H_
#define RUNNER_WIN32_WINDOW_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

// A class abstraction for a high DPI-aware Win32 Window. Intended to be
// inherited from by classes that wish to specialize with custom
// rendering and input handling
class Win32Window {
public:
  struct Point {
    unsigned int x;
    unsigned int y;
    Point(unsigned int x, unsigned int y) : x(x), y(y) {}
  };

  struct Size {
    unsigned int width;
    unsigned int height;
    Size(unsigned int width, unsigned int height)
        : width(width), height(height) {}
  };

  Win32Window();
  virtual ~Win32Window();

  // Creates a win32 window with |title| that is positioned and sized using
  // |origin| and |size|. New windows are created on the default monitor. Window
  // sizes are specified to the OS in physical pixels, hence to ensure a
  // consistent size this function will scale the inputted width and height as
  // as appropriate for the default monitor. The window is invisible until
  // |Show| is called. Returns true if the window was created successfully.
  bool Create(const std::wstring &title, const Point &origin, const Size &size);

  // Show the current window. Returns true if the window was successfully shown.
  bool Show();

  // Release OS resources associated with window.
  void Destroy();

  // Inserts |content| into the window tree.
  void SetChildContent(HWND content);

  // Returns the backing Window handle to enable clients to set icon and other
  // window properties. Returns nullptr if the window has been destroyed.
  HWND GetHandle();

  // If true, closing this window will quit the application.
  void SetQuitOnClose(bool quit_on_close);

  // Return a RECT representing the bounds of the current client area.
  RECT GetClientArea();

  // Keep the native overlapped-window capabilities while drawing the caption
  // in Flutter. The child surface forwards only resize-border hit tests.
  void SetCustomChrome(bool enabled);
  bool custom_chrome_enabled() const { return custom_chrome_enabled_; }
  LRESULT HitTestResizeBorder(LPARAM position) const;
  // Native title-bar height of this window in Flutter logical pixels:
  // SM_CYCAPTION plus the top sizing frame (SM_CYSIZEFRAME +
  // SM_CXPADDEDBORDER), all for this window's current DPI, divided by
  // GetDpiForWindow / 96. Returns 0 when the metric is unavailable.
  double CaptionHeightLogical() const;

  // Where Flutter draws the maximize button, in physical pixels of the client
  // area: the distance of its right edge from the client's right edge, its
  // top, and its size. The window then reports HTMAXBUTTON there, which is
  // what makes Windows 11 offer snap layouts on hover; since Flutter no
  // longer sees the mouse over the button, hover, press and click are
  // handled here. A zero width turns this off.
  void SetMaximizeButton(int right_inset, int top, int width, int height);
  bool maximize_hovered() const { return maximize_hovered_; }
  bool maximize_pressed() const { return maximize_pressed_; }

protected:
  // Hover or press of the maximize button changed.
  virtual void OnMaximizeButtonState() {}
  // Non-client mouse messages over the maximize button. Returns true with
  // |result| set when the message was consumed.
  bool HandleMaximizeButtonMessage(UINT message, WPARAM wparam,
                                   LRESULT *result);

  // The native window owns corner clipping, including the Flutter child HWND.
  void UpdateWindowCorners();
  // Processes and route salient window messages for mouse handling,
  // size change and DPI. Delegates handling of these to member overloads that
  // inheriting classes can handle.
  virtual LRESULT MessageHandler(HWND window, UINT const message,
                                 WPARAM const wparam,
                                 LPARAM const lparam) noexcept;

  // Called when CreateAndShow is called, allowing subclass window-related
  // setup. Subclasses should return false if setup fails.
  virtual bool OnCreate();

  // Called when Destroy is called.
  virtual void OnDestroy();

private:
  friend class WindowClassRegistrar;

  // OS callback called by message pump. Handles the WM_NCCREATE message which
  // is passed when the non-client area is being created and enables automatic
  // non-client DPI scaling so that the non-client area automatically
  // responds to changes in DPI. Filters native frame paints when Flutter
  // draws the frame, then routes remaining messages to MessageHandler.
  static LRESULT CALLBACK WndProc(HWND const window, UINT const message,
                                  WPARAM const wparam,
                                  LPARAM const lparam) noexcept;

  // Retrieves a class instance pointer for |window|
  static Win32Window *GetThisFromHandle(HWND const window) noexcept;

  // Update the window frame's theme to match the system theme.
  static void UpdateTheme(HWND const window);

  static LRESULT CALLBACK ChildSubclassProc(HWND window, UINT message,
                                            WPARAM wparam, LPARAM lparam,
                                            UINT_PTR id, DWORD_PTR reference);

  // Starts the system move or resize for a press on |hit_code|, without the
  // default non-client press handling. Returns false for other hit codes.
  bool BeginMoveOrResize(WPARAM hit_code, LPARAM position);
  bool InMaximizeButton(LPARAM screen_position) const;
  void SetMaximizeButtonState(bool hovered, bool pressed);

  int maximize_right_inset_ = 0;
  int maximize_top_ = 0;
  int maximize_width_ = 0;
  int maximize_height_ = 0;
  bool maximize_hovered_ = false;
  bool maximize_pressed_ = false;
  bool child_subclass_installed_ = false;
  bool custom_chrome_enabled_ = false;
  bool quit_on_close_ = false;
  bool updating_corners_ = false;
  bool corner_region_applied_ = false;
  int corner_preference_ = -1;
  int corner_region_width_ = 0;
  int corner_region_height_ = 0;
  UINT corner_region_dpi_ = 0;

  // window handle for top level window.
  HWND window_handle_ = nullptr;

  // window handle for hosted content.
  HWND child_content_ = nullptr;

  // Default (ocean) dark fallback brush preventing startup/resize white flashes.
  HBRUSH background_brush_ = nullptr;
};

#endif // RUNNER_WIN32_WINDOW_H_
