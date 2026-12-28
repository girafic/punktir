#include "image_clipboard.h"

#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <cstring>
#include <vector>

namespace {

using Bytes = std::vector<uint8_t>;

// Browsers and Office exchange PNG under this name.
UINT PngFormat() {
  static const UINT format = ::RegisterClipboardFormatW(L"PNG");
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

const Bytes* Find(const flutter::EncodableValue* arguments, const char* key) {
  const auto* values = std::get_if<flutter::EncodableMap>(arguments);
  if (values == nullptr) return nullptr;
  const auto found = values->find(flutter::EncodableValue(key));
  return found == values->end() ? nullptr : std::get_if<Bytes>(&found->second);
}

bool Write(HWND window, const flutter::EncodableValue* arguments) {
  const Bytes* png = Find(arguments, "png");
  if (png == nullptr || png->empty()) return false;
  OpenedClipboard clipboard(window);
  if (!clipboard.open() || !::EmptyClipboard()) return false;
  const bool done = Put(PngFormat(), *png);
  const Bytes* dib = Find(arguments, "dib");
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
        } else {
          result->NotImplemented();
        }
      });
  return channel;
}
