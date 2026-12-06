// Run with G_MESSAGES_DEBUG=atermius to see what Dart asks of the window.
#define G_LOG_DOMAIN "atermius"

#include "window_chrome.h"

#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include <cstring>
#include <string>

namespace {

constexpr char kChannelName[] = "atermius/window_chrome";

bool IsMap(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_MAP;
}

// A string argument of the "showTray" call, empty when absent.
std::string TrayText(FlValue* args, const char* name) {
  FlValue* value = fl_value_lookup_string(args, name);
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? std::string(fl_value_get_string(value))
             : std::string();
}

}  // namespace

WindowChrome::WindowChrome(GtkWindow* window) : window_(window) {
  g_object_add_weak_pointer(G_OBJECT(window_),
                            reinterpret_cast<gpointer*>(&window_));
  g_signal_connect(window_, "delete-event", G_CALLBACK(OnDeleteEvent), this);
  g_signal_connect(window_, "window-state-event",
                   G_CALLBACK(OnWindowStateEvent), this);
  g_signal_connect(window_, "notify::is-active", G_CALLBACK(OnActiveChanged),
                   this);
}

WindowChrome::~WindowChrome() {
  if (visibility_source_)
    g_source_remove(visibility_source_);
  // The status-area icon never outlives the window it stands for.
  tray_icon_.reset();
  if (geometry_channel_) {
    fl_method_channel_set_method_call_handler(geometry_channel_, nullptr,
                                              nullptr, nullptr);
    g_clear_object(&geometry_channel_);
  }
  if (channel_) {
    fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr,
                                              nullptr);
    g_clear_object(&channel_);
  }
  if (window_) {
    g_signal_handlers_disconnect_by_data(window_, this);
    g_object_remove_weak_pointer(G_OBJECT(window_),
                                 reinterpret_cast<gpointer*>(&window_));
  }
}

void WindowChrome::Attach(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel_ =
      fl_method_channel_new(messenger, kChannelName, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel_, OnMethodCall, this,
                                            nullptr);
  geometry_channel_ = fl_method_channel_new(
      messenger, "atermius/window_geometry", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(geometry_channel_, OnMethodCall,
                                            this, nullptr);
}

FlValue* WindowChrome::State() {
  gboolean maximized = FALSE;
  gboolean minimized = FALSE;
  gboolean focused = FALSE;
  if (window_) {
    focused = gtk_window_is_active(window_);
    // GDK's own record: GTK's is still the old one while a
    // window-state-event is being delivered.
    GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window_));
    const GdkWindowState state = gdk_window
                                     ? gdk_window_get_state(gdk_window)
                                     : static_cast<GdkWindowState>(0);
    maximized = (state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
    minimized = (state & GDK_WINDOW_STATE_ICONIFIED) != 0;
  }
  FlValue* state = fl_value_new_map();
  fl_value_set_string_take(state, "enabled", fl_value_new_bool(enabled_));
  // The system draws the title bar and its buttons.
  fl_value_set_string_take(state, "customFrame", fl_value_new_bool(FALSE));
  fl_value_set_string_take(state, "maximized", fl_value_new_bool(maximized));
  fl_value_set_string_take(state, "minimized", fl_value_new_bool(minimized));
  fl_value_set_string_take(state, "focused", fl_value_new_bool(focused));
  return state;
}

void WindowChrome::NotifyState() {
  if (!enabled_ || !channel_)
    return;
  g_autoptr(FlValue) state = State();
  fl_method_channel_invoke_method(channel_, "stateChanged", state, nullptr,
                                  nullptr, nullptr);
}

void WindowChrome::Invoke(const gchar* method) {
  if (channel_) {
    fl_method_channel_invoke_method(channel_, method, nullptr, nullptr,
                                    nullptr, nullptr);
  }
}

// static
void WindowChrome::OnMethodCall(FlMethodChannel* channel, FlMethodCall* call,
                                gpointer user_data) {
  static_cast<WindowChrome*>(user_data)->HandleMethodCall(call);
}

void WindowChrome::HandleMethodCall(FlMethodCall* call) {
  if (!window_) {
    fl_method_call_respond_error(call, "window_unavailable",
                                 "Window is closed", nullptr, nullptr);
    return;
  }
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_debug("window: %s", method);
  g_autoptr(FlValue) result = nullptr;
  if (strcmp(method, "enable") == 0) {
    enabled_ = true;
    result = State();
  } else if (strcmp(method, "tabDropPosition") == 0 ||
             strcmp(method, "tabDropTarget") == 0) {
    FlValue* x = IsMap(args) ? fl_value_lookup_string(args, "x") : nullptr;
    FlValue* y = IsMap(args) ? fl_value_lookup_string(args, "y") : nullptr;
    if (!x || !y || fl_value_get_type(x) != FL_VALUE_TYPE_INT ||
        fl_value_get_type(y) != FL_VALUE_TYPE_INT) {
      fl_method_call_respond_error(call, "invalid_position",
                                   "Expected point coordinates", nullptr, nullptr);
      return;
    }
    // Wayland does not expose global window coordinates. Its menu action
    // still returns a tab over the authenticated session socket.
#ifdef GDK_WINDOWING_X11
    GtkWidget* widget = GTK_WIDGET(window_);
    GdkDisplay* display = gtk_widget_get_display(widget);
    GtkWidget* view = gtk_bin_get_child(GTK_BIN(window_));
    GdkWindow* native = gtk_widget_get_window(widget);
    gint vx = 0, vy = 0, ox = 0, oy = 0;
    if (GDK_IS_X11_DISPLAY(display) && view && native &&
        gtk_widget_translate_coordinates(view, widget, 0, 0, &vx, &vy) &&
        gdk_window_get_origin(native, &ox, &oy)) {
      const gint scale = gtk_widget_get_scale_factor(view);
      gint px = static_cast<gint>(fl_value_get_int(x));
      gint py = static_cast<gint>(fl_value_get_int(y));
      bool accepted = true;
      if (strcmp(method, "tabDropTarget") == 0) {
        GdkDevice* pointer = gdk_seat_get_pointer(gdk_display_get_default_seat(display));
        GdkWindow* hit = pointer ? gdk_device_get_window_at_position(pointer, nullptr, nullptr) : nullptr;
        px = (px - ox - vx) * scale;
        py = (py - oy - vy) * scale;
        accepted = gtk_widget_get_visible(widget) &&
            !(gdk_window_get_state(native) & GDK_WINDOW_STATE_ICONIFIED) &&
            hit && gdk_window_get_toplevel(hit) == gdk_window_get_toplevel(native) &&
            px >= 0 && py >= 0 &&
            px < gtk_widget_get_allocated_width(view) * scale &&
            py < gtk_widget_get_allocated_height(view) * scale;
      } else {
        px = ox + vx + px / scale;
        py = oy + vy + py / scale;
      }
      if (accepted) {
        result = fl_value_new_map();
        fl_value_set_string_take(result, "x", fl_value_new_int(px));
        fl_value_set_string_take(result, "y", fl_value_new_int(py));
      }
    }
#endif
  } else if (strcmp(method, "getState") == 0) {
    result = State();
  } else if (strcmp(method, "enableCloseGuard") == 0) {
    FlValue* enabled =
        IsMap(args) ? fl_value_lookup_string(args, "enabled") : nullptr;
    if (!enabled || fl_value_get_type(enabled) != FL_VALUE_TYPE_BOOL) {
      fl_method_call_respond_error(call, "invalid_arguments",
                                   "Expected enabled boolean", nullptr,
                                   nullptr);
      return;
    }
    close_guard_enabled_ = fl_value_get_bool(enabled);
  } else if (strcmp(method, "showTray") == 0) {
    // Answered once the desktop has taken the icon, or has none to show.
    ShowTray(call, args);
    return;
  } else if (strcmp(method, "hideTray") == 0) {
    if (tray_icon_)
      tray_icon_->Remove();
  } else if (strcmp(method, "hide") == 0) {
    SetVisible(false);
  } else if (strcmp(method, "show") == 0) {
    SetVisible(true);
  } else if (strcmp(method, "close") == 0) {
    // As the title bar's close button: Dart is asked while it guards.
    gtk_window_close(window_);
  } else if (strcmp(method, "closeNow") == 0) {
    // Unguarded, the close reaches the engine, which ends the application
    // the way it always did.
    close_guard_enabled_ = false;
    gtk_window_close(window_);
  } else if (strcmp(method, "minimize") == 0) {
    gtk_window_iconify(window_);
  } else if (strcmp(method, "toggleMaximize") == 0) {
    if (gtk_window_is_maximized(window_))
      gtk_window_unmaximize(window_);
    else
      gtk_window_maximize(window_);
  } else if (strcmp(method, "beginDrag") == 0 ||
             strcmp(method, "showSystemMenu") == 0 ||
             strcmp(method, "setMaximizeButton") == 0) {
    // The system title bar does these itself.
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, result, nullptr);
}

void WindowChrome::ShowTray(FlMethodCall* call, FlValue* args) {
  if (!IsMap(args)) {
    fl_method_call_respond_error(call, "invalid_arguments",
                                 "Expected tray texts", nullptr, nullptr);
    return;
  }
  if (!tray_icon_) {
    tray_icon_ = std::make_unique<TrayIcon>(
        [this](TrayIcon::Action action) { OnTrayAction(action); },
        [this](const std::string& token) { OnActivationToken(token); });
  }
  g_object_ref(call);
  tray_icon_->Show(TrayText(args, "tooltip"), TrayText(args, "open"),
                   TrayText(args, "quit"), TrayText(args, "noticeTitle"),
                   TrayText(args, "notice"), [call](bool shown) {
                     g_autoptr(FlValue) result = fl_value_new_bool(shown);
                     fl_method_call_respond_success(call, result, nullptr);
                     g_object_unref(call);
                   });
}

// Wayland: the compositor's permission, handed over with the click on the
// icon, to bring the window to the front. GDK uses it up the next time the
// window is presented, which is when Dart shows it. X11 goes by the server's
// time instead (Show).
void WindowChrome::OnActivationToken(const std::string& token) {
#ifdef GDK_WINDOWING_WAYLAND
  if (!window_ || token.empty())
    return;
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window_));
  if (GDK_IS_WAYLAND_DISPLAY(display))
    gdk_wayland_display_set_startup_notification_id(display, token.c_str());
#endif
}

void WindowChrome::OnTrayAction(TrayIcon::Action action) {
  switch (action) {
    case TrayIcon::Action::kOpen:
      Invoke("trayOpen");
      break;
    case TrayIcon::Action::kQuit:
      Invoke("trayQuit");
      break;
    case TrayIcon::Action::kLost:
      // Nothing displays the icon any more. A window that is hidden, or
      // about to be, comes back at once, so that the process can always be
      // reached; and Dart hears it as a click on the icon, because it may be
      // just about to hide the window.
      if (window_ && (!gtk_widget_get_visible(GTK_WIDGET(window_)) ||
                      (visibility_source_ && !wanted_visible_))) {
        SetVisible(true);
      }
      Invoke("trayOpen");
      break;
  }
}

// Dart's calls can arrive in the middle of the window's own frame: while the
// view blocks in GDK's frame clock during a resize, the engine keeps running
// Dart there. Unmapping the window at that point takes its surface away
// under the drawing that follows, which crashes on Wayland. So showing and
// hiding always happen from the main loop itself, and the last request wins.
void WindowChrome::SetVisible(bool visible) {
  wanted_visible_ = visible;
  if (!visibility_source_) {
    visibility_source_ =
        g_idle_add_full(G_PRIORITY_DEFAULT, OnApplyVisibility, this, nullptr);
  }
}

// static
gboolean WindowChrome::OnApplyVisibility(gpointer user_data) {
  auto* self = static_cast<WindowChrome*>(user_data);
  if (g_main_depth() > 1) {
    // A main loop running inside some other callback: not yet.
    self->visibility_source_ = g_timeout_add(20, OnApplyVisibility, self);
    return G_SOURCE_REMOVE;
  }
  self->visibility_source_ = 0;
  if (self->window_) {
    if (self->wanted_visible_)
      self->Show();
    else
      self->Hide();
  }
  return G_SOURCE_REMOVE;
}

void WindowChrome::Hide() {
  GtkWidget* widget = GTK_WIDGET(window_);
  if (!gtk_widget_get_visible(widget))
    return;
  has_position_ = !gtk_window_is_maximized(window_);
  if (has_position_)
    gtk_window_get_position(window_, &position_x_, &position_y_);
  gtk_widget_hide(widget);
}

void WindowChrome::Show() {
  GtkWidget* widget = GTK_WIDGET(window_);
  if (!gtk_widget_get_visible(widget)) {
    if (has_position_)
      gtk_window_move(window_, position_x_, position_y_);
    gtk_widget_show(widget);
  }
  gtk_window_deiconify(window_);
  guint32 time = GDK_CURRENT_TIME;
#ifdef GDK_WINDOWING_X11
  // Asked for by Dart or the status-area icon, not by a key or button the
  // window manager could date: given only the time of the last input here,
  // it may leave the window behind the others.
  GdkWindow* gdk_window = gtk_widget_get_window(widget);
  if (gdk_window && GDK_IS_X11_WINDOW(gdk_window))
    time = gdk_x11_get_server_time(gdk_window);
#endif
  gtk_window_present_with_time(window_, time);
}

// static
gboolean WindowChrome::OnDeleteEvent(GtkWidget* widget, GdkEvent* event,
                                     gpointer user_data) {
  auto* self = static_cast<WindowChrome*>(user_data);
  // Before the Dart handshake closing stays what it was: the engine asks the
  // framework and ends the application.
  if (!self->close_guard_enabled_ || !self->channel_) {
    g_debug("window: close, unguarded");
    return FALSE;
  }
  g_debug("window: close, asking Dart");
  self->Invoke("closeRequested");
  return TRUE;
}

// static
gboolean WindowChrome::OnWindowStateEvent(GtkWidget* widget,
                                          GdkEventWindowState* event,
                                          gpointer user_data) {
  static_cast<WindowChrome*>(user_data)->NotifyState();
  return FALSE;
}

// static
void WindowChrome::OnActiveChanged(GObject* object, GParamSpec* pspec,
                                   gpointer user_data) {
  static_cast<WindowChrome*>(user_data)->NotifyState();
}
