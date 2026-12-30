#ifndef RUNNER_HANDOVER_H_
#define RUNNER_HANDOVER_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Someone opens a file while the app is running: Linux then starts it once
// more. That second one hands the file over to the window that was used last and
// ends, so that the file opens as a tab there, as on macOS. They find each other
// on the session bus.

// Hands the files in |arguments| over to a window that is already there. Returns
// FALSE if there is none, or if |arguments| are not only Penpot files.
gboolean hand_over(gchar** arguments);

// Gets the paths of files that were opened, a list of strings.
typedef void (*HandoverReceiver)(FlValue* paths, gpointer user_data);

// The other side: from now on, |window| can be found, and |receiver| gets what
// comes. Lasts until the end of the program.
void handover_start(GtkWindow* window, HandoverReceiver receiver,
                    gpointer user_data);

#endif  // RUNNER_HANDOVER_H_
