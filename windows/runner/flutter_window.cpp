#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "handover.h"
#include "image_clipboard.h"
#include "utils.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "punktir/desktop",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "ready") {
          // Files from the start are already in the arguments of main(). These
          // came right after it.
          is_ready_ = true;
          result->Success(flutter::EncodableValue(waiting_));
          waiting_.clear();
        } else if (call.method_name() == "window") {
          if (const auto* values =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            const auto title = values->find(flutter::EncodableValue("title"));
            if (title != values->end()) {
              if (const auto* text =
                      std::get_if<std::string>(&title->second)) {
                ::SetWindowTextW(GetHandle(), Utf16FromUtf8(*text).c_str());
              }
            }
          }
          result->Success();
        } else if (call.method_name() == "fullscreen") {
          const auto* on = std::get_if<bool>(call.arguments());
          SetFull(on != nullptr && *on);
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
  image_clipboard_ = CreateImageClipboard(
      flutter_controller_->engine()->messenger(), GetHandle());
  plugin_pages_ = std::make_unique<PluginPages>(
      flutter_controller_->engine()->messenger(),
      flutter_controller_->view()->GetNativeWindow());
  updates_ = std::make_unique<Updates>(
      flutter_controller_->engine()->messenger());
  ::DragAcceptFiles(GetHandle(), TRUE);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::TakeFiles(HWND hwnd, const std::vector<std::string>& files) {
  flutter::EncodableList paths;
  for (const std::string& file : files) {
    paths.push_back(flutter::EncodableValue(file));
  }
  const flutter::EncodableValue values(flutter::EncodableMap{
      {flutter::EncodableValue("paths"), flutter::EncodableValue(paths)},
  });
  if (channel_ && is_ready_) {
    channel_->InvokeMethod("files",
                           std::make_unique<flutter::EncodableValue>(values));
  } else {
    waiting_.push_back(values);
  }
  // Before the first frame it is still hidden, and comes by itself.
  if (!::IsWindowVisible(hwnd)) return;
  if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
  ::SetForegroundWindow(hwnd);
}

void FlutterWindow::HandleDrop(HWND hwnd, HDROP drop) {
  flutter::EncodableList paths;
  const UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
  for (UINT i = 0; i < count; i++) {
    std::wstring path(::DragQueryFileW(drop, i, nullptr, 0) + 1, L'\0');
    ::DragQueryFileW(drop, i, path.data(), static_cast<UINT>(path.size()));
    paths.push_back(flutter::EncodableValue(Utf8FromUtf16(path.c_str())));
  }
  POINT at = {};
  ::DragQueryPoint(drop, &at);
  ::DragFinish(drop);
  if (!channel_ || paths.empty()) return;
  const double scale = ::GetDpiForWindow(hwnd) / 96.0;
  channel_->InvokeMethod(
      "files",
      std::make_unique<flutter::EncodableValue>(flutter::EncodableMap{
          {flutter::EncodableValue("paths"), flutter::EncodableValue(paths)},
          {flutter::EncodableValue("x"), flutter::EncodableValue(at.x / scale)},
          {flutter::EncodableValue("y"), flutter::EncodableValue(at.y / scale)},
      }));
}

void FlutterWindow::SetFull(bool full) {
  HWND window = GetHandle();
  if (full == is_full_ || window == nullptr) return;
  const LONG style = ::GetWindowLong(window, GWL_STYLE);
  if (full) {
    MONITORINFO monitor = {sizeof(MONITORINFO)};
    if (!::GetWindowPlacement(window, &placement_) ||
        !::GetMonitorInfo(::MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                          &monitor)) {
      return;
    }
    ::SetWindowLong(window, GWL_STYLE, style & ~WS_OVERLAPPEDWINDOW);
    const RECT& area = monitor.rcMonitor;
    ::SetWindowPos(window, HWND_TOP, area.left, area.top,
                   area.right - area.left, area.bottom - area.top,
                   SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    ::SetWindowLong(window, GWL_STYLE, style | WS_OVERLAPPEDWINDOW);
    ::SetWindowPlacement(window, &placement_);
    ::SetWindowPos(window, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                       SWP_FRAMECHANGED);
  }
  is_full_ = full;
}

void FlutterWindow::OnDestroy() {
  channel_ = nullptr;
  image_clipboard_ = nullptr;
  plugin_pages_ = nullptr;
  updates_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (updates_ && updates_->Handle(message)) return 0;

  switch (message) {
    case WM_DROPFILES:
      HandleDrop(hwnd, reinterpret_cast<HDROP>(wparam));
      return 0;
    case WM_COPYDATA:
      if (const auto files =
              FilesIn(reinterpret_cast<const COPYDATASTRUCT*>(lparam))) {
        TakeFiles(hwnd, *files);
        return TRUE;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_MOVE:
      if (plugin_pages_) plugin_pages_->OnMoved();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
