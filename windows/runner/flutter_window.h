#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <shellapi.h>

#include <memory>
#include <string>
#include <vector>

#include "plugin_page.h"
#include "updates.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Counterpart of lib/platform/desktop_window.dart: title of the window and
  // files that someone drops on it.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      image_clipboard_;

  std::unique_ptr<PluginPages> plugin_pages_;

  std::unique_ptr<Updates> updates_;

  void HandleDrop(HWND hwnd, HDROP drop);

  // Opens |files| that another start of the app has handed over, and brings the
  // window to the front.
  void TakeFiles(HWND hwnd, const std::vector<std::string>& files);

  // Whether Dart listens. Until then, files wait here.
  bool is_ready_ = false;
  flutter::EncodableList waiting_;

  // Fills the screen or restores the window.
  void SetFull(bool full);
  bool is_full_ = false;
  WINDOWPLACEMENT placement_ = {sizeof(WINDOWPLACEMENT)};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
