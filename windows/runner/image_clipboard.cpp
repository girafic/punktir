#include "image_clipboard.h"

#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <cstring>
#include <cwchar>
#include <string>
#include <vector>

namespace {

using Bytes = std::vector<uint8_t>;

// Browsers and Office exchange PNG under this name.
UINT PngFormat() {
  static const UINT format = ::RegisterClipboardFormatW(L"PNG");
  return format;
}

// Browsers and Office exchange HTML under this name.
UINT HtmlFormat() {
  static const UINT format = ::RegisterClipboardFormatW(L"HTML Format");
  return format;
}

// Keeps the clipboard open. Sometimes another program has it at the moment.
class OpenedClipboard {
 public:
  explicit OpenedClipboard(HWND window) {
    for (int i = 0; i < 10 && !open_; i++) {
      if (i > 0) ::Sleep(10);
      open_ = ::OpenClipboard(window) != FALSE;
    }
  }
  ~OpenedClipboard() {
    if (open_) ::CloseClipboard();
  }
  OpenedClipboard(const OpenedClipboard&) = delete;
  OpenedClipboard& operator=(const OpenedClipboard&) = delete;

  bool open() const { return open_; }

 private:
  bool open_ = false;
};

bool Put(UINT format, const Bytes& bytes) {
  HGLOBAL memory = ::GlobalAlloc(GMEM_MOVEABLE, bytes.size());
  if (memory == nullptr) return false;
  if (void* target = ::GlobalLock(memory)) {
    std::memcpy(target, bytes.data(), bytes.size());
    ::GlobalUnlock(memory);
    // Afterwards the memory belongs to the clipboard.
    if (::SetClipboardData(format, memory) != nullptr) return true;
  }
  ::GlobalFree(memory);
  return false;
}

Bytes Get(UINT format) {
  HANDLE memory = ::GetClipboardData(format);
  if (memory == nullptr) return {};
  const void* source = ::GlobalLock(memory);
  if (source == nullptr) return {};
  Bytes bytes(::GlobalSize(memory));
  std::memcpy(bytes.data(), source, bytes.size());
  ::GlobalUnlock(memory);
  return bytes;
}

template <typename T>
const T* Find(const flutter::EncodableValue* arguments, const char* key) {
  const auto* values = std::get_if<flutter::EncodableMap>(arguments);
  if (values == nullptr) return nullptr;
  const auto found = values->find(flutter::EncodableValue(key));
  return found == values->end() ? nullptr : std::get_if<T>(&found->second);
}

bool Write(HWND window, const flutter::EncodableValue* arguments) {
  const Bytes* png = Find<Bytes>(arguments, "png");
  if (png == nullptr || png->empty()) return false;
  OpenedClipboard clipboard(window);
  if (!clipboard.open() || !::EmptyClipboard()) return false;
  const bool done = Put(PngFormat(), *png);
  const Bytes* dib = Find<Bytes>(arguments, "dib");
  return (dib != nullptr && Put(CF_DIBV5, *dib)) || done;
}

Bytes Read(HWND window) {
  // Files copied in the Explorer are not images.
  if (::IsClipboardFormatAvailable(CF_HDROP)) return {};
  OpenedClipboard clipboard(window);
  if (!clipboard.open()) return {};
  Bytes bytes = Get(PngFormat());
  return bytes.empty() ? Get(CF_DIB) : bytes;
}

bool WriteText(HWND window, const flutter::EncodableValue* arguments) {
  const auto* text = Find<std::string>(arguments, "text");
  const auto* html = Find<Bytes>(arguments, "format");
  if (text == nullptr || html == nullptr) return false;
  const int size = static_cast<int>(text->size());
  const int length =
      ::MultiByteToWideChar(CP_UTF8, 0, text->data(), size, nullptr, 0);
  // With the zero at the end.
  Bytes wide((static_cast<size_t>(length) + 1) * sizeof(wchar_t));
  ::MultiByteToWideChar(CP_UTF8, 0, text->data(), size,
                        reinterpret_cast<wchar_t*>(wide.data()), length);
  OpenedClipboard clipboard(window);
  if (!clipboard.open() || !::EmptyClipboard()) return false;
  return Put(CF_UNICODETEXT, wide) && Put(HtmlFormat(), *html);
}

std::string TextOf(const Bytes& bytes) {
  const auto* wide = reinterpret_cast<const wchar_t*>(bytes.data());
  const size_t most = bytes.size() / sizeof(wchar_t);
  const int length =
      most == 0 ? 0 : static_cast<int>(::wcsnlen(wide, most));
  if (length == 0) return {};
  std::string text(
      ::WideCharToMultiByte(CP_UTF8, 0, wide, length, nullptr, 0, nullptr,
                            nullptr),
      '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide, length, text.data(),
                        static_cast<int>(text.size()), nullptr, nullptr);
  return text;
}

// Nothing if another program has the clipboard.
flutter::EncodableValue ReadText(HWND window) {
  OpenedClipboard clipboard(window);
  if (!clipboard.open()) return flutter::EncodableValue();
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("text"),
       flutter::EncodableValue(TextOf(Get(CF_UNICODETEXT)))},
      {flutter::EncodableValue("html"),
       flutter::EncodableValue(Get(HtmlFormat()))},
  });
}

}  // namespace

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateImageClipboard(flutter::BinaryMessenger* messenger, HWND window) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "punktir/clipboard",
          &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [window](const flutter::MethodCall<flutter::EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                   result) {
        if (call.method_name() == "write") {
          result->Success(
              flutter::EncodableValue(Write(window, call.arguments())));
        } else if (call.method_name() == "read") {
          Bytes bytes = Read(window);
          if (bytes.empty()) {
            result->Success();
          } else {
            result->Success(flutter::EncodableValue(std::move(bytes)));
          }
        } else if (call.method_name() == "writeText") {
          result->Success(
              flutter::EncodableValue(WriteText(window, call.arguments())));
        } else if (call.method_name() == "readText") {
          result->Success(ReadText(window));
        } else {
          result->NotImplemented();
        }
      });
  return channel;
}
