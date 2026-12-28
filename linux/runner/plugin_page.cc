#include "plugin_page.h"

#include <dlfcn.h>
#include <glib/gstdio.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <string>
#include <type_traits>

namespace {

// The few functions of WebKitGTK 4 that are needed here. Its objects are only
// passed on, so their types do not matter.
struct WebKit {
  GtkWidget* (*view_new)();
  void (*load_html)(gpointer view, const gchar* html, const gchar* base);
  void (*run_javascript)(gpointer view, const gchar* script, GCancellable*,
                         GAsyncReadyCallback, gpointer);
  gpointer (*get_settings)(gpointer view);
  gpointer (*get_context)(gpointer view);
  gpointer (*get_content_manager)(gpointer view);
  void (*set_background_color)(gpointer view, const GdkRGBA*);
  void (*get_snapshot)(gpointer view, int region, int options, GCancellable*,
                       GAsyncReadyCallback, gpointer);
  cairo_surface_t* (*get_snapshot_finish)(gpointer view, GAsyncResult*,
                                          GError**);
  gboolean (*register_handler)(gpointer manager, const gchar* name);
  gpointer (*result_get_js_value)(gpointer result);
  gpointer (*navigation_get_action)(gpointer decision);
  gpointer (*action_get_request)(gpointer action);
  const gchar* (*request_get_uri)(gpointer request);
  gboolean (*response_is_supported)(gpointer decision);
  void (*decision_ignore)(gpointer decision);
  void (*decision_download)(gpointer decision);
  void (*download_cancel)(gpointer download);
  gpointer (*download_get_view)(gpointer download);
  void (*download_set_destination)(gpointer download, const gchar* uri);
  char* (*value_to_string)(gpointer value);
};

// `nullptr` if it is not installed.
const WebKit* load_webkit() {
  static WebKit webkit = {};
  static bool is_there = [] {
    void* library = dlopen("libwebkit2gtk-4.1.so.0", RTLD_NOW | RTLD_LOCAL);
    if (library == nullptr) {
      library = dlopen("libwebkit2gtk-4.0.so.37", RTLD_NOW | RTLD_LOCAL);
    }
    if (library == nullptr) return false;
    bool is_complete = true;
    const auto find = [&](auto& function, const char* name) {
      function = reinterpret_cast<std::decay_t<decltype(function)>>(
          dlsym(library, name));
      if (function == nullptr) {
        g_warning("WebKitGTK has no %s", name);
        is_complete = false;
      }
    };
    find(webkit.view_new, "webkit_web_view_new");
    find(webkit.load_html, "webkit_web_view_load_html");
    find(webkit.run_javascript, "webkit_web_view_run_javascript");
    find(webkit.get_settings, "webkit_web_view_get_settings");
    find(webkit.get_context, "webkit_web_view_get_context");
    find(webkit.get_content_manager,
         "webkit_web_view_get_user_content_manager");
    find(webkit.set_background_color, "webkit_web_view_set_background_color");
    find(webkit.get_snapshot, "webkit_web_view_get_snapshot");
    find(webkit.get_snapshot_finish, "webkit_web_view_get_snapshot_finish");
    find(webkit.register_handler,
         "webkit_user_content_manager_register_script_message_handler");
    find(webkit.result_get_js_value, "webkit_javascript_result_get_js_value");
    find(webkit.navigation_get_action,
         "webkit_navigation_policy_decision_get_navigation_action");
    find(webkit.action_get_request, "webkit_navigation_action_get_request");
    find(webkit.request_get_uri, "webkit_uri_request_get_uri");
    find(webkit.response_is_supported,
         "webkit_response_policy_decision_is_mime_type_supported");
    find(webkit.decision_ignore, "webkit_policy_decision_ignore");
    find(webkit.decision_download, "webkit_policy_decision_download");
    find(webkit.download_cancel, "webkit_download_cancel");
    find(webkit.download_get_view, "webkit_download_get_web_view");
    find(webkit.download_set_destination, "webkit_download_set_destination");
    // From JavaScriptCore, which WebKitGTK brings along.
    find(webkit.value_to_string, "jsc_value_to_string");
    return is_complete;
  }();
  return is_there ? &webkit : nullptr;
}

// Numbers from the enumerations of WebKitGTK.
constexpr int kNewWindowAction = 1;
constexpr int kResponse = 2;
constexpr int kNeverAccelerate = 2;

struct Page {
  FlMethodChannel* channel = nullptr;
  GtkWidget* view = nullptr;
  GdkRectangle place = {0, 0, 1, 1};
  bool may_download = false;
  bool may_paste = false;
};

struct Pages {
  FlView* flutter = nullptr;
  GtkOverlay* overlay = nullptr;
  FlMethodChannel* channel = nullptr;
  std::map<int64_t, std::unique_ptr<Page>> all;
};

FlValue* value_of(FlValue* map, const char* key, FlValueType type) {
  FlValue* value = fl_value_lookup_string(map, key);
  return value != nullptr && fl_value_get_type(value) == type ? value : nullptr;
}

const gchar* text_of(FlValue* map, const char* key) {
  FlValue* value = value_of(map, key, FL_VALUE_TYPE_STRING);
  return value == nullptr ? "" : fl_value_get_string(value);
}

bool flag_of(FlValue* map, const char* key) {
  FlValue* value = value_of(map, key, FL_VALUE_TYPE_BOOL);
  return value != nullptr && fl_value_get_bool(value);
}

int number_of(FlValue* map, const char* key) {
  FlValue* value = value_of(map, key, FL_VALUE_TYPE_FLOAT);
  return value == nullptr
             ? 0
             : static_cast<int>(std::lround(fl_value_get_float(value)));
}

void tell(Page* page, const char* method, const char* text) {
  g_autoptr(FlValue) value = fl_value_new_string(text == nullptr ? "" : text);
  fl_method_channel_invoke_method(page->channel, method, value, nullptr,
                                  nullptr, nullptr);
}

// The page of the plugin itself is in a frame and only talks to the shell
// around it.
void message_cb(gpointer manager, gpointer result, gpointer user_data) {
  const WebKit* webkit = load_webkit();
  g_autofree char* text =
      webkit->value_to_string(webkit->result_get_js_value(result));
  tell(static_cast<Page*>(user_data), "message", text);
}

// The sandbox of the frame keeps the page from replacing the shell, see
// lib/ui/plugin_web_view.dart. Links to new windows go to the browser.
gboolean policy_cb(gpointer view, gpointer decision, int type,
                   gpointer user_data) {
  const WebKit* webkit = load_webkit();
  Page* page = static_cast<Page*>(user_data);
  if (type == kNewWindowAction) {
    tell(page, "open",
         webkit->request_get_uri(webkit->action_get_request(
             webkit->navigation_get_action(decision))));
    webkit->decision_ignore(decision);
    return TRUE;
  }
  if (type == kResponse && !webkit->response_is_supported(decision)) {
    if (page->may_download) {
      webkit->decision_download(decision);
    } else {
      webkit->decision_ignore(decision);
    }
    return TRUE;
  }
  return FALSE;
}

gboolean destination_cb(gpointer download, const gchar* name,
                        gpointer user_data) {
  GtkWidget* view = static_cast<GtkWidget*>(user_data);
  GtkFileChooserNative* dialog = gtk_file_chooser_native_new(
      nullptr, GTK_WINDOW(gtk_widget_get_toplevel(view)),
      GTK_FILE_CHOOSER_ACTION_SAVE, nullptr, nullptr);
  GtkFileChooser* chooser = GTK_FILE_CHOOSER(dialog);
  gtk_file_chooser_set_do_overwrite_confirmation(chooser, TRUE);
  gtk_file_chooser_set_current_name(chooser, name);
  g_autofree gchar* uri =
      gtk_native_dialog_run(GTK_NATIVE_DIALOG(dialog)) == GTK_RESPONSE_ACCEPT
          ? gtk_file_chooser_get_uri(chooser)
          : nullptr;
  g_object_unref(dialog);
  const WebKit* webkit = load_webkit();
  if (uri == nullptr) {
    webkit->download_cancel(download);
  } else {
    g_autofree gchar* path = g_filename_from_uri(uri, nullptr, nullptr);
    // Replacing is confirmed already, but WebKit wants a free place.
    if (path != nullptr) g_unlink(path);
    webkit->download_set_destination(download, uri);
  }
  return TRUE;
}

// All pages share the context, so it also hears of the downloads of others.
void download_cb(gpointer context, gpointer download, gpointer user_data) {
  const WebKit* webkit = load_webkit();
  gpointer view = webkit->download_get_view(download);
  if (view == nullptr) return;
  const bool may = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(view), "may")) != 0;
  if (!may) {
    webkit->download_cancel(download);
    return;
  }
  g_signal_connect(download, "decide-destination", G_CALLBACK(destination_cb),
                   view);
}

gboolean permission_cb(gpointer view, gpointer request, gpointer user_data) {
  Page* page = static_cast<Page*>(user_data);
  // The rest is refused by WebKit.
  if (!page->may_paste ||
      g_strcmp0(G_OBJECT_TYPE_NAME(request),
                "WebKitClipboardPermissionRequest") != 0) {
    return FALSE;
  }
  using Allow = void (*)(gpointer);
  static const Allow allow = [] {
    void* library = dlopen("libwebkit2gtk-4.1.so.0", RTLD_NOW | RTLD_NOLOAD);
    return library == nullptr
               ? nullptr
               : reinterpret_cast<Allow>(
                     dlsym(library, "webkit_permission_request_allow"));
  }();
  if (allow == nullptr) return FALSE;
  allow(request);
  return TRUE;
}

gboolean position_cb(GtkOverlay* overlay, GtkWidget* widget,
                     GdkRectangle* place, gpointer user_data) {
  const Pages* pages = static_cast<Pages*>(user_data);
  for (const auto& entry : pages->all) {
    if (entry.second->view != widget) continue;
    *place = entry.second->place;
    return TRUE;
  }
  return FALSE;
}

// The names belong to functions in assets/plugins/window.html.
void page_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                  gpointer user_data) {
  Page* page = static_cast<Page*>(user_data);
  const gchar* name = fl_method_call_get_name(call);
  FlValue* text = fl_method_call_get_args(call);
  if ((g_strcmp0(name, "receive") == 0 || g_strcmp0(name, "tint") == 0) &&
      page->view != nullptr && text != nullptr &&
      fl_value_get_type(text) == FL_VALUE_TYPE_STRING) {
    // The text is JSON and therefore valid JavaScript too.
    g_autofree gchar* script = g_strdup_printf("%s(%s); undefined", name,
                                               fl_value_get_string(text));
    load_webkit()->run_javascript(page->view, script, nullptr, nullptr,
                                  nullptr);
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

void create(Pages* pages, FlMethodCall* call, FlValue* options) {
  FlValue* number = value_of(options, "id", FL_VALUE_TYPE_INT);
  const WebKit* webkit = load_webkit();
  if (number == nullptr || webkit == nullptr) {
    fl_method_call_respond_error(call, "missing", "WebKitGTK is missing",
                                 nullptr, nullptr);
    return;
  }
  const int64_t id = fl_value_get_int(number);
  auto page = std::make_unique<Page>();
  page->may_download = flag_of(options, "downloads");
  page->may_paste = flag_of(options, "clipboard");

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  const std::string name = "punktir/plugin_page/" + std::to_string(id);
  page->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(pages->flutter)),
      name.c_str(), FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(page->channel, page_call_cb,
                                            page.get(), nullptr);

  GtkWidget* view = webkit->view_new();
  page->view = view;
  gpointer settings = webkit->get_settings(view);
  g_object_set(settings,
               // Some graphics drivers leave the page empty otherwise.
               "hardware-acceleration-policy", kNeverAccelerate,
#ifndef NDEBUG
               "enable-developer-extras", TRUE,
#endif
               nullptr);
  GdkRGBA background;
  if (gdk_rgba_parse(&background, text_of(options, "background"))) {
    webkit->set_background_color(view, &background);
  }
  gpointer manager = webkit->get_content_manager(view);
  g_signal_connect(manager, "script-message-received::plugin",
                   G_CALLBACK(message_cb), page.get());
  webkit->register_handler(manager, "plugin");
  g_signal_connect(view, "decide-policy", G_CALLBACK(policy_cb), page.get());
  g_signal_connect(view, "permission-request", G_CALLBACK(permission_cb),
                   page.get());
  g_object_set_data(G_OBJECT(view), "may",
                    GINT_TO_POINTER(page->may_download ? 1 : 0));
  static gpointer known = nullptr;
  gpointer context = webkit->get_context(view);
  if (context != known) {
    known = context;
    g_signal_connect(context, "download-started", G_CALLBACK(download_cb),
                     nullptr);
  }

  pages->all[id] = std::move(page);
  gtk_overlay_add_overlay(pages->overlay, view);
  webkit->load_html(view, text_of(options, "html"), text_of(options, "base"));
  fl_method_call_respond_success(call, nullptr, nullptr);
}

void place(Page* page, FlValue* values) {
  // GTK counts in the same units as Flutter.
  page->place = {number_of(values, "x"), number_of(values, "y"),
                 std::max(1, number_of(values, "width")),
                 std::max(1, number_of(values, "height"))};
  gtk_widget_set_visible(page->view, flag_of(values, "visible"));
  gtk_widget_queue_resize(page->view);
}

cairo_status_t append_cb(void* closure, const unsigned char* data,
                         unsigned int length) {
  g_byte_array_append(static_cast<GByteArray*>(closure), data, length);
  return CAIRO_STATUS_SUCCESS;
}

void picture_cb(GObject* view, GAsyncResult* result, gpointer user_data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(user_data);
  cairo_surface_t* surface =
      load_webkit()->get_snapshot_finish(view, result, nullptr);
  if (surface == nullptr) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  g_autoptr(GByteArray) png = g_byte_array_new();
  cairo_surface_write_to_png_stream(surface, append_cb, png);
  cairo_surface_destroy(surface);
  g_autoptr(FlValue) bytes = fl_value_new_uint8_list(png->data, png->len);
  fl_method_call_respond_success(call, bytes, nullptr);
}

void close_page(Page* page) {
  fl_method_channel_set_method_call_handler(page->channel, nullptr, nullptr,
                                            nullptr);
  g_signal_handlers_disconnect_by_data(page->view, page);
  g_signal_handlers_disconnect_by_data(
      load_webkit()->get_content_manager(page->view), page);
  gtk_widget_destroy(page->view);
  g_object_unref(page->channel);
}

void pages_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                   gpointer user_data) {
  Pages* pages = static_cast<Pages*>(user_data);
  const gchar* name = fl_method_call_get_name(call);
  FlValue* values = fl_method_call_get_args(call);
  const FlValueType type =
      values == nullptr ? FL_VALUE_TYPE_NULL : fl_value_get_type(values);
  FlValue* number = type == FL_VALUE_TYPE_INT   ? values
                    : type == FL_VALUE_TYPE_MAP ? value_of(values, "id",
                                                           FL_VALUE_TYPE_INT)
                                                : nullptr;
  const auto page = number == nullptr
                        ? pages->all.end()
                        : pages->all.find(fl_value_get_int(number));
  const bool is_known = page != pages->all.end();

  if (g_strcmp0(name, "create") == 0 && type == FL_VALUE_TYPE_MAP) {
    create(pages, call, values);
    return;
  }
  if (g_strcmp0(name, "picture") == 0 && is_known) {
    load_webkit()->get_snapshot(page->second->view, 0, 0, nullptr, picture_cb,
                                g_object_ref(call));
    return;
  }
  if (g_strcmp0(name, "place") == 0 && is_known) {
    place(page->second.get(), values);
  } else if (g_strcmp0(name, "keyboard") == 0 && !pages->all.empty()) {
    // Otherwise the page keeps it even after a click beside it.
    gtk_widget_grab_focus(GTK_WIDGET(pages->flutter));
  } else if (g_strcmp0(name, "close") == 0 && is_known) {
    close_page(page->second.get());
    pages->all.erase(page);
    gtk_widget_grab_focus(GTK_WIDGET(pages->flutter));
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

}  // namespace

void plugin_pages_start(FlView* view, GtkOverlay* overlay) {
  // Stays until the app ends, there is only one window.
  static Pages pages;
  pages.flutter = view;
  pages.overlay = overlay;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  pages.channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "punktir/plugin_pages", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(pages.channel, pages_call_cb,
                                            &pages, nullptr);
  g_signal_connect(overlay, "get-child-position", G_CALLBACK(position_cb),
                   &pages);
}
