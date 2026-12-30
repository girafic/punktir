#include "handover.h"

static const gchar kName[] = APPLICATION_ID ".Files";
static const gchar kPath[] = "/de/girafic/punktir";
static const gchar kInterface[] = APPLICATION_ID ".Files";
static const gchar kDescription[] =
    "<node>"
    "  <interface name='" APPLICATION_ID ".Files'>"
    "    <method name='Open'>"
    "      <arg type='as' name='uris' direction='in'/>"
    "      <arg type='s' name='token' direction='in'/>"
    "    </method>"
    "  </interface>"
    "</node>";

static gboolean is_penpot_file(const gchar* path) {
  if (path == nullptr) return FALSE;
  g_autofree gchar* lower = g_ascii_strdown(path, -1);
  return g_str_has_suffix(lower, ".penpot") &&
         g_file_test(path, G_FILE_TEST_IS_REGULAR);
}

gboolean hand_over(gchar** arguments) {
  if (arguments == nullptr || *arguments == nullptr) return FALSE;
  g_auto(GVariantBuilder) uris;
  g_variant_builder_init(&uris, G_VARIANT_TYPE("as"));
  for (gchar** argument = arguments; *argument != nullptr; argument++) {
    // The other program has another folder that it works in.
    g_autoptr(GFile) file = g_file_new_for_commandline_arg(*argument);
    g_autofree gchar* path = g_file_get_path(file);
    if (!is_penpot_file(path)) return FALSE;
    g_autofree gchar* uri = g_file_get_uri(file);
    g_variant_builder_add(&uris, "s", uri);
  }

  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
  if (bus == nullptr) return FALSE;
  // With what the desktop gave this program, the window may come to the front.
  const gchar* token = g_getenv("XDG_ACTIVATION_TOKEN");
  if (token == nullptr) token = g_getenv("DESKTOP_STARTUP_ID");
  g_autoptr(GVariant) answer = g_dbus_connection_call_sync(
      bus, kName, kPath, kInterface, "Open",
      g_variant_new("(ass)", &uris, token == nullptr ? "" : token), nullptr,
      G_DBUS_CALL_FLAGS_NO_AUTO_START, 10000, nullptr, nullptr);
  return answer != nullptr;
}

// There is one window per program, see lib/platform/desktop_window.dart.
static GtkWindow* window_ = nullptr;
static HandoverReceiver receiver_ = nullptr;
static gpointer receiver_data_ = nullptr;
static GDBusConnection* bus_ = nullptr;
static guint owner_ = 0;
static gboolean is_owner_ = FALSE;

static void open_files(GVariant* parameters) {
  g_autoptr(GVariantIter) uris = nullptr;
  const gchar* token = nullptr;
  g_variant_get(parameters, "(as&s)", &uris, &token);
  g_autoptr(FlValue) paths = fl_value_new_list();
  const gchar* uri = nullptr;
  while (g_variant_iter_next(uris, "&s", &uri)) {
    g_autofree gchar* path = g_filename_from_uri(uri, nullptr, nullptr);
    if (is_penpot_file(path)) {
      fl_value_append_take(paths, fl_value_new_string(path));
    }
  }
  if (fl_value_get_length(paths) == 0) return;
  receiver_(paths, receiver_data_);
  // Before the first frame it is still hidden, and comes by itself.
  if (!gtk_widget_get_visible(GTK_WIDGET(window_))) return;
  if (*token != '\0') gtk_window_set_startup_id(window_, token);
  gtk_window_present(window_);
}

static void method_call_cb(GDBusConnection* bus, const gchar* sender,
                           const gchar* path, const gchar* interface,
                           const gchar* method, GVariant* parameters,
                           GDBusMethodInvocation* invocation,
                           gpointer user_data) {
  // It is the only method, and GLib has checked the parameters.
  open_files(parameters);
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

static void name_acquired_cb(GDBusConnection* bus, const gchar* name,
                             gpointer user_data) {
  is_owner_ = TRUE;
}

static void name_lost_cb(GDBusConnection* bus, const gchar* name,
                         gpointer user_data) {
  is_owner_ = FALSE;
}

// The name belongs to one window at a time. The others wait in line, so one of
// them gets it when that window closes.
static void take_name(gboolean replace) {
  if (owner_ != 0) g_bus_unown_name(owner_);
  gint flags = G_BUS_NAME_OWNER_FLAGS_ALLOW_REPLACEMENT;
  if (replace) flags |= G_BUS_NAME_OWNER_FLAGS_REPLACE;
  owner_ = g_bus_own_name_on_connection(
      bus_, kName, static_cast<GBusNameOwnerFlags>(flags), name_acquired_cb,
      name_lost_cb, nullptr, nullptr);
}

// Files go to the window that was used last.
static void active_cb(GtkWindow* window, GParamSpec* property,
                      gpointer user_data) {
  if (gtk_window_is_active(window) && !is_owner_) take_name(TRUE);
}

static void bus_cb(GObject* source, GAsyncResult* result, gpointer user_data) {
  bus_ = g_bus_get_finish(result, nullptr);
  if (bus_ == nullptr) return;
  g_autoptr(GDBusNodeInfo) description =
      g_dbus_node_info_new_for_xml(kDescription, nullptr);
  static const GDBusInterfaceVTable kTable = {method_call_cb, nullptr, nullptr,
                                              {nullptr}};
  if (g_dbus_connection_register_object(bus_, kPath, description->interfaces[0],
                                        &kTable, nullptr, nullptr,
                                        nullptr) == 0) {
    return;
  }
  take_name(TRUE);
  g_signal_connect(window_, "notify::is-active", G_CALLBACK(active_cb),
                   nullptr);
}

void handover_start(GtkWindow* window, HandoverReceiver receiver,
                    gpointer user_data) {
  window_ = window;
  receiver_ = receiver;
  receiver_data_ = user_data;
  g_bus_get(G_BUS_TYPE_SESSION, nullptr, bus_cb, nullptr);
}
