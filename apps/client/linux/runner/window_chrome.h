#ifndef RUNNER_WINDOW_CHROME_H_
#define RUNNER_WINDOW_CHROME_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <memory>
#include <string>

#include "tray_icon.h"

// This process's own window for Dart: the "atermius/window_chrome" channel of
// lib/platform/window_chrome.dart. The system title bar stays, so the state
// says customFrame: false and Flutter draws no caption buttons. What Dart
// gets is the window's lifetime: once it enables the close guard, closing the
// window asks Dart, which then really closes it (closeNow) or hides it and
// keeps the process running behind an icon in the status area (TrayIcon).
class WindowChrome {
 public:
  // To be created before the Flutter view: a guarded close is then seen here
  // ahead of the engine's own handling of the window's delete-event.
  explicit WindowChrome(GtkWindow* window);
  ~WindowChrome();

  WindowChrome(const WindowChrome&) = delete;
  WindowChrome& operator=(const WindowChrome&) = delete;

  // Starts answering Dart.
  void Attach(FlBinaryMessenger* messenger);

 private:
  FlValue* State();
  void NotifyState();
  void Invoke(const gchar* method);
  void HandleMethodCall(FlMethodCall* call);
  void ShowTray(FlMethodCall* call, FlValue* args);
  void OnTrayAction(TrayIcon::Action action);
  void OnActivationToken(const std::string& token);
  void SetVisible(bool visible);
  void Hide();
  void Show();

  static void OnMethodCall(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data);
  static gboolean OnDeleteEvent(GtkWidget* widget, GdkEvent* event,
                                gpointer user_data);
  static gboolean OnWindowStateEvent(GtkWidget* widget,
                                     GdkEventWindowState* event,
                                     gpointer user_data);
  static void OnActiveChanged(GObject* object, GParamSpec* pspec,
                              gpointer user_data);
  static gboolean OnApplyVisibility(gpointer user_data);

  // Cleared by GObject when the window is finalized.
  GtkWindow* window_;
  FlMethodChannel* channel_ = nullptr;
  FlMethodChannel* geometry_channel_ = nullptr;
  std::unique_ptr<TrayIcon> tray_icon_;
  // Dart asked for the bridge; before that it is told nothing.
  bool enabled_ = false;
  bool close_guard_enabled_ = false;
  // What Dart last asked for, applied from the main loop (SetVisible).
  bool wanted_visible_ = false;
  guint visibility_source_ = 0;
  // Where the window was when it was hidden: a window manager places a
  // window anew each time it is mapped.
  bool has_position_ = false;
  gint position_x_ = 0;
  gint position_y_ = 0;
};

#endif  // RUNNER_WINDOW_CHROME_H_
