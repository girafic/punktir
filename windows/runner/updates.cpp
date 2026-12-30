#include "updates.h"

#include <flutter/standard_method_codec.h>

#include <algorithm>

#include "handover.h"

namespace {

// The names in windows/installer/punktir.iss.
constexpr const wchar_t kInstalled[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\"
    L"{8D9B4C1E-52F6-4B0B-9C5D-3E1F7A60D2A4}_is1";
constexpr const wchar_t kUpdateMutex[] = L"de.girafic.punktir.update";
constexpr const wchar_t kWish[] = L"de.girafic.punktir.open";
constexpr const char kUpdated[] = "--updated";

// All programs get the same number for it.
UINT RestartMessage() {
  static const UINT message =
      ::RegisterWindowMessageW(L"de.girafic.punktir.restart");
  return message;
}

std::wstring OwnFolder() {
  std::wstring path(32768, L'\0');
  const DWORD length = ::GetModuleFileNameW(nullptr, path.data(),
                                            static_cast<DWORD>(path.size()));
  path.resize(length);
  const size_t end = path.find_last_of(L'\\');
  return end == std::wstring::npos ? std::wstring() : path.substr(0, end);
}

// Whether the installer has put this very copy here, and remembers it in
// |root|.
bool IsInstalledIn(HKEY root) {
  wchar_t value[2048] = {};
  DWORD size = sizeof(value);
  if (::RegGetValueW(root, kInstalled, L"InstallLocation",
                     RRF_RT_REG_SZ, nullptr, value, &size) != ERROR_SUCCESS) {
    return false;
  }
  std::wstring folder(value);
  while (!folder.empty() && folder.back() == L'\\') folder.pop_back();
  return !folder.empty() &&
         ::CompareStringOrdinal(folder.c_str(), -1, OwnFolder().c_str(), -1,
                                TRUE) == CSTR_EQUAL;
}

flutter::EncodableValue Owner() {
  if (IsInstalledIn(HKEY_CURRENT_USER)) return flutter::EncodableValue("me");
  if (IsInstalledIn(HKEY_LOCAL_MACHINE)) {
    return flutter::EncodableValue("everyone");
  }
  return flutter::EncodableValue();
}

}  // namespace

Updates::Updates(flutter::BinaryMessenger* messenger)
    : channel_(
          std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
              messenger, "punktir/update",
              &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "installed") {
          result->Success(Owner());
        } else if (call.method_name() == "others") {
          result->Success(flutter::EncodableValue(
              static_cast<int>(OtherWindows().size())));
        } else if (call.method_name() == "closeOthers") {
          for (HWND window : OtherWindows()) {
            // They may have to ask something.
            DWORD process = 0;
            ::GetWindowThreadProcessId(window, &process);
            ::AllowSetForegroundWindow(process);
            ::PostMessageW(window, RestartMessage(), 0, 0);
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

bool Updates::Handle(UINT message) {
  if (message != RestartMessage()) return false;
  channel_->InvokeMethod("restart", nullptr);
  return true;
}

bool IsBeingReplaced(std::vector<std::string>* arguments) {
  const auto updated =
      std::find(arguments->begin(), arguments->end(), kUpdated);
  if (updated != arguments->end()) {
    // The installer is still there, but it is done.
    arguments->erase(updated);
    return false;
  }
  HANDLE mutex = ::OpenMutexW(SYNCHRONIZE, FALSE, kUpdateMutex);
  if (mutex == nullptr && ::GetLastError() != ERROR_ACCESS_DENIED) {
    return false;
  }
  if (mutex != nullptr) ::CloseHandle(mutex);
  // The installer looks for this file when it is done.
  std::wstring folder(MAX_PATH + 1, L'\0');
  folder.resize(
      ::GetTempPathW(static_cast<DWORD>(folder.size()), folder.data()));
  HANDLE wish =
      ::CreateFileW((folder + kWish).c_str(), GENERIC_WRITE, 0, nullptr,
                    CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (wish != INVALID_HANDLE_VALUE) ::CloseHandle(wish);
  return true;
}
