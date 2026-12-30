#include "handover.h"

#include <algorithm>
#include <cwctype>

#include "utils.h"

namespace {

// “PNKT”, so that no other message gets mixed up with this one.
constexpr ULONG_PTR kFiles = 0x504E4B54;

// As in win32_window.cpp.
constexpr const wchar_t kWindowClass[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

// As long as a path can get in Windows.
constexpr DWORD kLongest = 32768;

// Full path of the program that |process| runs, empty if Windows does not tell.
std::wstring ProgramOf(DWORD process) {
  HANDLE handle =
      ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process);
  if (handle == nullptr) return std::wstring();
  std::wstring path(kLongest, L'\0');
  DWORD length = kLongest;
  const BOOL found =
      ::QueryFullProcessImageNameW(handle, 0, path.data(), &length);
  ::CloseHandle(handle);
  path.resize(found ? length : 0);
  return path;
}

struct Search {
  std::wstring program;
  std::vector<HWND> windows;
};

// The windows come from front to back, the last one used is the first.
BOOL CALLBACK Collect(HWND window, LPARAM pointer) {
  auto* search = reinterpret_cast<Search*>(pointer);
  wchar_t name[64] = {};
  ::GetClassNameW(window, name, 64);
  if (std::wstring(name) != kWindowClass) return TRUE;
  DWORD process = 0;
  ::GetWindowThreadProcessId(window, &process);
  if (process == ::GetCurrentProcessId()) return TRUE;
  const std::wstring program = ProgramOf(process);
  if (!program.empty() &&
      ::CompareStringOrdinal(program.c_str(), -1, search->program.c_str(), -1,
                             TRUE) == CSTR_EQUAL) {
    search->windows.push_back(window);
  }
  return TRUE;
}

bool IsPenpotFile(const std::wstring& path) {
  static const std::wstring kEnding = L".penpot";
  if (path.size() <= kEnding.size()) return false;
  std::wstring ending = path.substr(path.size() - kEnding.size());
  std::transform(ending.begin(), ending.end(), ending.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(::towlower(c)); });
  return ending == kEnding &&
         ::GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES;
}

}  // namespace

StartTurn::StartTurn()
    : mutex_(::CreateMutexW(nullptr, FALSE, L"Local\\de.girafic.punktir.start")) {
  // If the other one hangs, two windows are better than none.
  if (mutex_ != nullptr) ::WaitForSingleObject(mutex_, 10000);
}

StartTurn::~StartTurn() { Done(); }

void StartTurn::Done() {
  if (mutex_ == nullptr) return;
  ::ReleaseMutex(mutex_);
  ::CloseHandle(mutex_);
  mutex_ = nullptr;
}

void MarkAsRunning() {
  // Windows removes it together with the program.
  ::CreateMutexW(nullptr, FALSE, L"de.girafic.punktir");
}

std::vector<HWND> OtherWindows() {
  Search search = {ProgramOf(::GetCurrentProcessId()), {}};
  if (!search.program.empty()) {
    ::EnumWindows(Collect, reinterpret_cast<LPARAM>(&search));
  }
  return search.windows;
}

bool HandOver(const std::vector<std::string>& arguments) {
  if (arguments.empty()) return false;
  std::wstring paths;
  for (const std::string& argument : arguments) {
    // The other program has another folder that it works in.
    std::wstring path(kLongest, L'\0');
    const DWORD length = ::GetFullPathNameW(Utf16FromUtf8(argument).c_str(),
                                            kLongest, path.data(), nullptr);
    if (length == 0 || length >= kLongest) return false;
    path.resize(length);
    if (!IsPenpotFile(path)) return false;
    paths += path;
    paths += L'\0';
  }

  COPYDATASTRUCT data = {
      kFiles, static_cast<DWORD>(paths.size() * sizeof(wchar_t)), paths.data()};
  for (HWND window : OtherWindows()) {
    // Only the program that someone has just started may bring a window to the
    // front. It passes this on.
    DWORD process = 0;
    ::GetWindowThreadProcessId(window, &process);
    ::AllowSetForegroundWindow(process);
    DWORD_PTR taken = FALSE;
    if (::SendMessageTimeoutW(window, WM_COPYDATA, 0,
                              reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG,
                              10000, &taken) != 0 &&
        taken == TRUE) {
      return true;
    }
  }
  return false;
}

std::optional<std::vector<std::string>> FilesIn(const COPYDATASTRUCT* data) {
  if (data == nullptr || data->dwData != kFiles || data->lpData == nullptr ||
      data->cbData % sizeof(wchar_t) != 0) {
    return std::nullopt;
  }
  const std::wstring paths(static_cast<const wchar_t*>(data->lpData),
                           data->cbData / sizeof(wchar_t));
  std::vector<std::string> files;
  size_t start = 0;
  for (size_t end; (end = paths.find(L'\0', start)) != std::wstring::npos;
       start = end + 1) {
    const std::wstring path = paths.substr(start, end - start);
    if (IsPenpotFile(path)) files.push_back(Utf8FromUtf16(path.c_str()));
  }
  if (files.empty()) return std::nullopt;
  return files;
}
