#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"
#include "handover.h"
#include "plugin_page.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* channel;
  FlMethodChannel* clipboard;
  // Files that came before Dart listens. nullptr as soon as it does.
  FlValue* waiting;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Counterpart of lib/platform/desktop_window.dart: title of the window and
// files that someone drops on it.
static void method_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* name = fl_method_call_get_name(call);
  if (g_strcmp0(name, "ready") == 0) {
    // Files from the start are already in the arguments of main(). These came
    // right after it.
    g_autoptr(FlValue) waiting = self->waiting != nullptr
                                     ? self->waiting
                                     : fl_value_new_list();
    self->waiting = nullptr;
    fl_method_call_respond_success(call, waiting, nullptr);
  } else if (g_strcmp0(name, "window") == 0) {
    FlValue* values = fl_method_call_get_args(call);
    FlValue* title = fl_value_lookup_string(values, "title");
    if (title != nullptr && fl_value_get_type(title) == FL_VALUE_TYPE_STRING) {
      gtk_window_set_title(self->window, fl_value_get_string(title));
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (g_strcmp0(name, "fullscreen") == 0) {
    FlValue* on = fl_method_call_get_args(call);
    if (on != nullptr && fl_value_get_type(on) == FL_VALUE_TYPE_BOOL &&
        fl_value_get_bool(on)) {
      gtk_window_fullscreen(self->window);
    } else {
      gtk_window_unfullscreen(self->window);
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

// Counterpart of lib/platform/image_clipboard.dart: images on the clipboard.
static gboolean write_image(FlValue* values) {
  FlValue* png = values == nullptr || fl_value_get_type(values) != FL_VALUE_TYPE_MAP
                     ? nullptr
                     : fl_value_lookup_string(values, "png");
  if (png == nullptr || fl_value_get_type(png) != FL_VALUE_TYPE_UINT8_LIST) {
    return FALSE;
  }
  g_autoptr(GdkPixbufLoader) loader = gdk_pixbuf_loader_new();
  gboolean loaded =
      gdk_pixbuf_loader_write(loader, fl_value_get_uint8_list(png),
                              fl_value_get_length(png), nullptr);
  // Close it after an error too, otherwise GTK warns.
  loaded = gdk_pixbuf_loader_close(loader, nullptr) && loaded;
  GdkPixbuf* image = loaded ? gdk_pixbuf_loader_get_pixbuf(loader) : nullptr;
  if (image == nullptr) return FALSE;
  GtkClipboard* clipboard = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
  gtk_clipboard_set_image(clipboard, image);
  // This way it is kept even after the app has quit.
  gtk_clipboard_set_can_store(clipboard, nullptr, 0);
  return TRUE;
}

static void image_received_cb(GtkClipboard* clipboard, GdkPixbuf* image,
                              gpointer user_data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(user_data);
  g_autofree gchar* bytes = nullptr;
  gsize length = 0;
  if (image == nullptr ||
      !gdk_pixbuf_save_to_buffer(image, &bytes, &length, "png", nullptr,
                                 nullptr)) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  g_autoptr(FlValue) png = fl_value_new_uint8_list(
      reinterpret_cast<const uint8_t*>(bytes), length);
  fl_method_call_respond_success(call, png, nullptr);
}

// Counterpart of lib/platform/text_clipboard.dart: text with its HTML.
static const guint kPlain = 0;
static const guint kHtml = 1;

static void text_requested_cb(GtkClipboard* clipboard, GtkSelectionData* data,
                              guint info, gpointer user_data) {
  FlValue* values = static_cast<FlValue*>(user_data);
  if (info == kHtml) {
    const gchar* html =
        fl_value_get_string(fl_value_lookup_string(values, "html"));
    gtk_selection_data_set(data, gtk_selection_data_get_target(data), 8,
                           reinterpret_cast<const guchar*>(html), strlen(html));
  } else {
    gtk_selection_data_set_text(
        data, fl_value_get_string(fl_value_lookup_string(values, "text")), -1);
  }
}

static void text_cleared_cb(GtkClipboard* clipboard, gpointer user_data) {
  fl_value_unref(static_cast<FlValue*>(user_data));
}

static gboolean write_text(FlValue* values) {
  if (values == nullptr || fl_value_get_type(values) != FL_VALUE_TYPE_MAP) {
    return FALSE;
  }
  static const gchar* const kKeys[] = {"text", "html"};
  for (const gchar* key : kKeys) {
    FlValue* value = fl_value_lookup_string(values, key);
    if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
      return FALSE;
    }
  }
  GtkTargetList* targets = gtk_target_list_new(nullptr, 0);
  gtk_target_list_add(targets, gdk_atom_intern_static_string("text/html"), 0,
                      kHtml);
  gtk_target_list_add_text_targets(targets, kPlain);
  gint count = 0;
  GtkTargetEntry* table = gtk_target_table_new_from_list(targets, &count);
  GtkClipboard* clipboard = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
  const gboolean done =
      gtk_clipboard_set_with_data(clipboard, table, count, text_requested_cb,
                                  text_cleared_cb, fl_value_ref(values));
  if (done) {
    gtk_clipboard_set_can_store(clipboard, nullptr, 0);
  } else {
    fl_value_unref(values);
  }
  gtk_target_table_free(table, count);
  gtk_target_list_unref(targets);
  return done;
}

static void text_received_cb(GtkClipboard* clipboard, const gchar* text,
                             gpointer user_data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(user_data);
  FlValue* values =
      static_cast<FlValue*>(g_object_get_data(G_OBJECT(call), "found"));
  if (text != nullptr) {
    fl_value_set_string_take(values, "text", fl_value_new_string(text));
  }
  fl_method_call_respond_success(call, values, nullptr);
}

static void html_received_cb(GtkClipboard* clipboard, GtkSelectionData* data,
                             gpointer user_data) {
  FlValue* values = fl_value_new_map();
  const gint length = gtk_selection_data_get_length(data);
  if (length > 0) {
    fl_value_set_string_take(
        values, "html",
        fl_value_new_uint8_list(gtk_selection_data_get_data(data), length));
  }
  g_object_set_data_full(G_OBJECT(user_data), "found", values,
                         reinterpret_cast<GDestroyNotify>(fl_value_unref));
  gtk_clipboard_request_text(clipboard, text_received_cb, user_data);
}

static void clipboard_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                              gpointer user_data) {
  const gchar* name = fl_method_call_get_name(call);
  if (g_strcmp0(name, "write") == 0) {
    g_autoptr(FlValue) done =
        fl_value_new_bool(write_image(fl_method_call_get_args(call)));
    fl_method_call_respond_success(call, done, nullptr);
  } else if (g_strcmp0(name, "read") == 0) {
    gtk_clipboard_request_image(gtk_clipboard_get(GDK_SELECTION_CLIPBOARD),
                                image_received_cb, g_object_ref(call));
  } else if (g_strcmp0(name, "writeText") == 0) {
    g_autoptr(FlValue) done =
        fl_value_new_bool(write_text(fl_method_call_get_args(call)));
    fl_method_call_respond_success(call, done, nullptr);
  } else if (g_strcmp0(name, "readText") == 0) {
    gtk_clipboard_request_contents(
        gtk_clipboard_get(GDK_SELECTION_CLIPBOARD),
        gdk_atom_intern_static_string("text/html"), html_received_cb,
        g_object_ref(call));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

static void drag_data_received_cb(GtkWidget* widget, GdkDragContext* context,
                                  gint x, gint y, GtkSelectionData* data,
                                  guint info, guint time, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_auto(GStrv) uris = gtk_selection_data_get_uris(data);
  if (uris == nullptr) return;
  g_autoptr(FlValue) paths = fl_value_new_list();
  for (gchar** uri = uris; *uri != nullptr; uri++) {
    g_autofree gchar* path = g_filename_from_uri(*uri, nullptr, nullptr);
    if (path != nullptr) fl_value_append_take(paths, fl_value_new_string(path));
  }
  if (fl_value_get_length(paths) == 0) return;
  g_autoptr(FlValue) arguments = fl_value_new_map();
  fl_value_set_string(arguments, "paths", paths);
  fl_value_set_string_take(arguments, "x", fl_value_new_float(x));
  fl_value_set_string_take(arguments, "y", fl_value_new_float(y));
  fl_method_channel_invoke_method(self->channel, "files", arguments, nullptr,
                                  nullptr, nullptr);
}

// Another start of the app has handed over files.
static void files_received_cb(FlValue* paths, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlValue) arguments = fl_value_new_map();
  fl_value_set_string(arguments, "paths", paths);
  if (self->waiting != nullptr) {
    fl_value_append(self->waiting, arguments);
  } else {
    fl_method_channel_invoke_method(self->channel, "files", arguments, nullptr,
                                    nullptr, nullptr);
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  gtk_window_set_default_size(window, 1440, 900);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "Punktir");

  // The icon is next to the program, see CMakeLists.txt.
  g_autofree gchar* self_path = g_file_read_link("/proc/self/exe", nullptr);
  if (self_path != nullptr) {
    g_autofree gchar* directory = g_path_get_dirname(self_path);
    g_autofree gchar* icon =
        g_build_filename(directory, "data", "app_icon.png", nullptr);
    gtk_window_set_icon_from_file(window, icon, nullptr);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  // The pages of plugins lie above the view.
  GtkWidget* overlay = gtk_overlay_new();
  gtk_widget_show(overlay);
  gtk_container_add(GTK_CONTAINER(window), overlay);
  gtk_container_add(GTK_CONTAINER(overlay), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "punktir/desktop", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb, self,
                                            nullptr);
  self->clipboard = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "punktir/clipboard", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->clipboard, clipboard_call_cb,
                                            nullptr, nullptr);
  plugin_pages_start(view, GTK_OVERLAY(overlay));
  gtk_drag_dest_set(GTK_WIDGET(view), GTK_DEST_DEFAULT_ALL, nullptr, 0,
                    GDK_ACTION_COPY);
  gtk_drag_dest_add_uri_targets(GTK_WIDGET(view));
  g_signal_connect(view, "drag-data-received",
                   G_CALLBACK(drag_data_received_cb), self);
  handover_start(window, files_received_cb, self);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  // If the app is already running, files open there.
  if (hand_over(self->dart_entrypoint_arguments)) {
    *exit_status = 0;
    return TRUE;
  }

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->channel);
  g_clear_object(&self->clipboard);
  g_clear_pointer(&self->waiting, fl_value_unref);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->waiting = fl_value_new_list();
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
