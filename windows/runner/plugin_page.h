#ifndef RUNNER_PLUGIN_PAGE_H_
#define RUNNER_PLUGIN_PAGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <map>
#include <memory>

// Pages in the windows of plugins, counterpart of lib/ui/system_page.dart.
//
// WebView2 shows them, in processes of its own. They cannot reach anything in
// the app except the channel for messages. Each one is a window above the view
// of Flutter.
class PluginPages {
 public:
  // |view| is the window that Flutter draws in.
  PluginPages(flutter::BinaryMessenger* messenger, HWND view);
  ~PluginPages();

  PluginPages(const PluginPages&) = delete;
  PluginPages& operator=(const PluginPages&) = delete;

  // The window of the app has moved, menus of a page open beside it.
  void OnMoved();

 private:
  class Page;
  using Channel = flutter::MethodChannel<flutter::EncodableValue>;

  // Gives it back to Flutter.
  void TakeKeyboard() const;
  std::shared_ptr<Page> Find(const flutter::EncodableValue* id) const;

  flutter::BinaryMessenger* messenger_;
  HWND view_;
  std::unique_ptr<Channel> channel_;
  std::map<int, std::shared_ptr<Page>> pages_;
};

#endif  // RUNNER_PLUGIN_PAGE_H_
