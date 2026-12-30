#ifndef RUNNER_HANDOVER_H_
#define RUNNER_HANDOVER_H_

#include <windows.h>

#include <optional>
#include <string>
#include <vector>

// Someone double-clicks a file while the app is running: Windows then starts it
// once more. That second one hands the file over to the window that was used
// last and ends, so that the file opens as a tab there, as on macOS.

// Lets one start after the other look for a window, from its creation until
// |Done|. Explorer starts the app once per file when several are opened.
class StartTurn {
 public:
  StartTurn();
  ~StartTurn();

  void Done();

 private:
  HANDLE mutex_;
};

// Tells the installer that the app is running, see
// windows/installer/punktir.iss. Lasts until the end of the program.
void MarkAsRunning();

// Hands the files in |arguments| over to a window of the same program. Returns
// false if there is none, or if |arguments| are not only Penpot files.
bool HandOver(const std::vector<std::string>& arguments);

// The windows of the same program in other processes, the last one used is the
// first.
std::vector<HWND> OtherWindows();

// The other side: the files in a WM_COPYDATA, nothing if it is about something
// else.
std::optional<std::vector<std::string>> FilesIn(const COPYDATASTRUCT* data);

#endif  // RUNNER_HANDOVER_H_
