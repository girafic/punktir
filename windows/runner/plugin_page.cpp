#include "plugin_page.h"

#include <WebView2.h>
#include <flutter/standard_method_codec.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <wrl.h>

#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <utility>
#include <vector>

#include "utils.h"

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Result = std::shared_ptr<flutter::MethodResult<EncodableValue>>;

template <typename T>
T ValueOf(const EncodableMap& map, const char* key, T otherwise) {
  const auto entry = map.find(EncodableValue(key));
  if (entry == map.end()) return otherwise;
  const auto* value = std::get_if<T>(&entry->second);
  return value == nullptr ? otherwise : *value;
}

// Takes over what WebView2 has allocated.
std::string TextOf(LPWSTR text) {
  if (text == nullptr) return {};
  std::string result = Utf8FromUtf16(text);
  ::CoTaskMemFree(text);
  return result;
}

// Where the pages keep what they remember.
std::wstring DataFolder() {
  std::wstring folder;
  PWSTR local = nullptr;
  if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr,
                                       &local))) {
    folder = std::wstring(local) + L"\\de.girafic\\punktir\\WebView2";
    ::SHCreateDirectoryExW(nullptr, folder.c_str(), nullptr);
  }
  ::CoTaskMemFree(local);
  return folder;
}

std::vector<uint8_t> BytesOf(IStream* stream) {
  std::vector<uint8_t> bytes;
  STATSTG state = {};
  if (FAILED(stream->Stat(&state, STATFLAG_NONAME)) ||
      FAILED(stream->Seek({}, STREAM_SEEK_SET, nullptr))) {
    return bytes;
  }
  bytes.resize(static_cast<size_t>(state.cbSize.QuadPart));
  ULONG read = 0;
  if (FAILED(stream->Read(bytes.data(), static_cast<ULONG>(bytes.size()),
                          &read))) {
    return {};
  }
  bytes.resize(read);
  return bytes;
}

}  // namespace

class PluginPages::Page : public std::enable_shared_from_this<Page> {
 public:
  Page(flutter::BinaryMessenger* messenger, HWND view, int id,
       const EncodableMap& options)
      : view_(view),
        html_(ValueOf<std::string>(options, "html", "")),
        // The shell gets an address on the server of the plugin, but that
        // server is never asked for it.
        address_(Utf16FromUtf8(ValueOf<std::string>(options, "base", "") +
                               "punktir-plugin-window")),
        background_(ValueOf<std::string>(options, "background", "")),
        may_download_(ValueOf<bool>(options, "downloads", false)),
        may_paste_(ValueOf<bool>(options, "clipboard", false)),
        channel_(messenger, "punktir/plugin_page/" + std::to_string(id),
                 &flutter::StandardMethodCodec::GetInstance()) {
    channel_.SetMethodCallHandler(
        [this](const flutter::MethodCall<EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
          // The names belong to functions in assets/plugins/window.html.
          const auto* text = std::get_if<std::string>(call.arguments());
          if (text != nullptr && (call.method_name() == "receive" ||
                                  call.method_name() == "tint")) {
            Run(call.method_name(), *text);
          }
          result->Success();
        });
  }

  void Open(const Result& result) {
    const std::weak_ptr<Page> weak = weak_from_this();
    const std::wstring folder = DataFolder();
    const HRESULT started = ::CreateCoreWebView2EnvironmentWithOptions(
        nullptr, folder.empty() ? nullptr : folder.c_str(), nullptr,
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
            [weak, result](HRESULT error,
                           ICoreWebView2Environment* environment) -> HRESULT {
              const auto page = weak.lock();
              if (page == nullptr) {
                result->Success();
              } else if (FAILED(error) || environment == nullptr) {
                Fail(result, error);
              } else {
                page->OpenIn(environment, result);
              }
              return S_OK;
            })
            .Get());
    if (FAILED(started)) Fail(result, started);
  }

  void Place(const EncodableMap& place) {
    const double scale = ::GetDpiForWindow(view_) / 96.0;
    const auto at = [&](const char* key) {
      return ValueOf<double>(place, key, 0) * scale;
    };
    const double x = at("x"), y = at("y");
    bounds_ = {std::lround(x), std::lround(y), std::lround(x + at("width")),
               std::lround(y + at("height"))};
    is_visible_ = ValueOf<bool>(place, "visible", true);
    Apply();
  }

  void Picture(const Result& result) {
    ComPtr<IStream> stream;
    stream.Attach(::SHCreateMemStream(nullptr, 0));
    if (page_ == nullptr || stream == nullptr ||
        FAILED(page_->CapturePreview(
            COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG, stream.Get(),
            Callback<ICoreWebView2CapturePreviewCompletedHandler>(
                [stream, result](HRESULT error) -> HRESULT {
                  if (FAILED(error)) {
                    result->Success();
                  } else {
                    result->Success(EncodableValue(BytesOf(stream.Get())));
                  }
                  return S_OK;
                })
                .Get()))) {
      result->Success();
    }
  }

  void Close() {
    channel_.SetMethodCallHandler(nullptr);
    if (controller_ != nullptr) controller_->Close();
    controller_ = nullptr;
    page_ = nullptr;
  }

  void OnMoved() {
    if (controller_ != nullptr) controller_->NotifyParentWindowPositionChanged();
  }

 private:
  static void Fail(const Result& result, HRESULT error) {
    result->Error(
        error == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ? "missing"
                                                          : "failed",
        "WebView2: " + std::to_string(error));
  }

  void OpenIn(ICoreWebView2Environment* environment, const Result& result) {
    environment_ = environment;
    const std::weak_ptr<Page> weak = weak_from_this();
    const HRESULT started = environment->CreateCoreWebView2Controller(
        view_,
        Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
            [weak, result](HRESULT error,
                           ICoreWebView2Controller* controller) -> HRESULT {
              const auto page = weak.lock();
              if (FAILED(error) || controller == nullptr) {
                Fail(result, error);
              } else if (page == nullptr || page->is_closed_) {
                controller->Close();
                result->Success();
              } else {
                page->Start(controller);
                result->Success();
              }
              return S_OK;
            })
            .Get());
    if (FAILED(started)) Fail(result, started);
  }

  void Start(ICoreWebView2Controller* controller) {
    controller_ = controller;
    controller_->get_CoreWebView2(&page_);
    if (page_ == nullptr) return;
    SetLook();
    SetLimits();
    Listen();
    Apply();
    page_->Navigate(address_.c_str());
  }

  void SetLook() {
    // Otherwise it is white until the page is there.
    ComPtr<ICoreWebView2Controller2> controller;
    if (background_.size() == 7 && SUCCEEDED(controller_.As(&controller))) {
      const unsigned long color =
          std::strtoul(background_.c_str() + 1, nullptr, 16);
      controller->put_DefaultBackgroundColor(
          {255, static_cast<BYTE>(color >> 16), static_cast<BYTE>(color >> 8),
           static_cast<BYTE>(color)});
    }
    ComPtr<ICoreWebView2Settings> settings;
    if (FAILED(page_->get_Settings(&settings))) return;
    settings->put_IsStatusBarEnabled(FALSE);
    settings->put_IsZoomControlEnabled(FALSE);
#ifdef NDEBUG
    settings->put_AreDevToolsEnabled(FALSE);
#endif
    // Reloading and searching belong to the app.
    ComPtr<ICoreWebView2Settings3> keys;
    if (SUCCEEDED(settings.As(&keys))) {
      keys->put_AreBrowserAcceleratorKeysEnabled(FALSE);
    }
    ComPtr<ICoreWebView2Settings4> filling;
    if (SUCCEEDED(settings.As(&filling))) {
      filling->put_IsPasswordAutosaveEnabled(FALSE);
      filling->put_IsGeneralAutofillEnabled(FALSE);
    }
  }

  // What the page may do and where it may go.
  void SetLimits() {
    EventRegistrationToken token = {};
    // Only the frame may go elsewhere, the shell stays.
    page_->add_NavigationStarting(
        Callback<ICoreWebView2NavigationStartingEventHandler>(
            [this](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs*
                                       args) -> HRESULT {
              if (is_loading_) {
                is_loading_ = false;
                return S_OK;
              }
              LPWSTR url = nullptr;
              args->get_Uri(&url);
              args->put_Cancel(TRUE);
              Tell("open", TextOf(url));
              return S_OK;
            })
            .Get(),
        &token);
    page_->add_NewWindowRequested(
        Callback<ICoreWebView2NewWindowRequestedEventHandler>(
            [this](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs*
                                       args) -> HRESULT {
              LPWSTR url = nullptr;
              args->get_Uri(&url);
              args->put_Handled(TRUE);
              Tell("open", TextOf(url));
              return S_OK;
            })
            .Get(),
        &token);
    page_->add_PermissionRequested(
        Callback<ICoreWebView2PermissionRequestedEventHandler>(
            [this](ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs*
                                       args) -> HRESULT {
              COREWEBVIEW2_PERMISSION_KIND kind =
                  COREWEBVIEW2_PERMISSION_KIND_UNKNOWN_PERMISSION;
              args->get_PermissionKind(&kind);
              const bool agrees =
                  may_paste_ &&
                  kind == COREWEBVIEW2_PERMISSION_KIND_CLIPBOARD_READ;
              args->put_State(agrees ? COREWEBVIEW2_PERMISSION_STATE_ALLOW
                                     : COREWEBVIEW2_PERMISSION_STATE_DENY);
              return S_OK;
            })
            .Get(),
        &token);
    ComPtr<ICoreWebView2_4> loading;
    if (!may_download_ && SUCCEEDED(page_.As(&loading))) {
      loading->add_DownloadStarting(
          Callback<ICoreWebView2DownloadStartingEventHandler>(
              [](ICoreWebView2*,
                 ICoreWebView2DownloadStartingEventArgs* args) -> HRESULT {
                return args->put_Cancel(TRUE);
              })
              .Get(),
          &token);
    }
  }

  void Listen() {
    EventRegistrationToken token = {};
    page_->AddWebResourceRequestedFilter(
        address_.c_str(), COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
    page_->add_WebResourceRequested(
        Callback<ICoreWebView2WebResourceRequestedEventHandler>(
            [this](ICoreWebView2*, ICoreWebView2WebResourceRequestedEventArgs*
                                       args) -> HRESULT {
              ComPtr<IStream> stream;
              stream.Attach(::SHCreateMemStream(
                  reinterpret_cast<const BYTE*>(html_.data()),
                  static_cast<UINT>(html_.size())));
              ComPtr<ICoreWebView2WebResourceResponse> response;
              environment_->CreateWebResourceResponse(
                  stream.Get(), 200, L"OK",
                  L"Content-Type: text/html; charset=utf-8", &response);
              return args->put_Response(response.Get());
            })
            .Get(),
        &token);
    // Only the shell reaches this, the page of the plugin is in a frame.
    page_->add_WebMessageReceived(
        Callback<ICoreWebView2WebMessageReceivedEventHandler>(
            [this](ICoreWebView2*, ICoreWebView2WebMessageReceivedEventArgs*
                                       args) -> HRESULT {
              LPWSTR text = nullptr;
              if (SUCCEEDED(args->TryGetWebMessageAsString(&text))) {
                Tell("message", TextOf(text));
              }
              return S_OK;
            })
            .Get(),
        &token);
  }

  void Apply() {
    if (controller_ == nullptr) return;
    controller_->put_Bounds(bounds_);
    controller_->put_IsVisible(is_visible_ ? TRUE : FALSE);
  }

  // |text| is JSON and therefore valid JavaScript too.
  void Run(const std::string& function, const std::string& text) {
    if (page_ == nullptr) return;
    page_->ExecuteScript(
        Utf16FromUtf8(function + "(" + text + "); undefined").c_str(), nullptr);
  }

  void Tell(const char* method, const std::string& text) {
    channel_.InvokeMethod(method, std::make_unique<EncodableValue>(text));
  }

 public:
  // Closed before WebView2 was ready.
  bool is_closed_ = false;

 private:
  const HWND view_;
  const std::string html_;
  const std::wstring address_;
  const std::string background_;
  const bool may_download_;
  const bool may_paste_;
  Channel channel_;

  ComPtr<ICoreWebView2Environment> environment_;
  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2> page_;
  RECT bounds_ = {};
  bool is_visible_ = false;
  bool is_loading_ = true;
};

PluginPages::PluginPages(flutter::BinaryMessenger* messenger, HWND view)
    : messenger_(messenger),
      view_(view),
      channel_(std::make_unique<Channel>(
          messenger, "punktir/plugin_pages",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> answer) {
        const Result result = std::move(answer);
        const std::string& name = call.method_name();
        const auto* values = std::get_if<EncodableMap>(call.arguments());
        if (name == "create" && values != nullptr) {
          const int id = ValueOf<int>(*values, "id", 0);
          const auto page =
              std::make_shared<Page>(messenger_, view_, id, *values);
          pages_[id] = page;
          page->Open(result);
        } else if (name == "place" && values != nullptr) {
          const auto id = values->find(EncodableValue("id"));
          if (id != values->end()) {
            if (const auto page = Find(&id->second)) page->Place(*values);
          }
          result->Success();
        } else if (name == "picture") {
          if (const auto page = Find(call.arguments())) {
            page->Picture(result);
          } else {
            result->Success();
          }
        } else if (name == "keyboard") {
          // Otherwise the page keeps it even after a click beside it.
          if (!pages_.empty()) TakeKeyboard();
          result->Success();
        } else if (name == "close") {
          if (const auto page = Find(call.arguments())) {
            page->is_closed_ = true;
            page->Close();
            pages_.erase(std::get<int>(*call.arguments()));
            TakeKeyboard();
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

PluginPages::~PluginPages() {
  channel_->SetMethodCallHandler(nullptr);
  for (const auto& [id, page] : pages_) {
    page->is_closed_ = true;
    page->Close();
  }
}

std::shared_ptr<PluginPages::Page> PluginPages::Find(
    const EncodableValue* id) const {
  const auto* number = id == nullptr ? nullptr : std::get_if<int>(id);
  if (number == nullptr) return nullptr;
  const auto page = pages_.find(*number);
  return page == pages_.end() ? nullptr : page->second;
}

void PluginPages::TakeKeyboard() const {
  // It would bring the app to the front otherwise.
  if (::GetActiveWindow() == ::GetAncestor(view_, GA_ROOT)) ::SetFocus(view_);
}

void PluginPages::OnMoved() {
  for (const auto& [id, page] : pages_) page->OnMoved();
}
