#ifndef RUNNER_PLUGIN_PAGE_H_
#define RUNNER_PLUGIN_PAGE_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Pages in the windows of plugins, counterpart of lib/ui/system_page.dart.
//
// WebKitGTK shows them, in processes of its own. They cannot reach anything in
// the app except the channel for messages. Each one is a widget in |overlay|,
// above |view|, in which Flutter draws.
//
// Not every system has WebKitGTK, so it is only loaded when a plugin opens a
// window. Without it, everything else still works.
void plugin_pages_start(FlView* view, GtkOverlay* overlay);

#endif  // RUNNER_PLUGIN_PAGE_H_
