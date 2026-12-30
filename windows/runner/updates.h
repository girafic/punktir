#ifndef RUNNER_UPDATES_H_
#define RUNNER_UPDATES_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <string>
#include <vector>

// Counterpart of lib/platform/windows_updater.dart: who has installed the app,
// and what the other windows are doing. The installer waits until all of them
// are gone, see windows/installer/punktir.iss.
class Updates {
 public:
  explicit Updates(flutter::BinaryMessenger* messenger);

  // Whether |message| comes from another window that restarts the app.
  bool Handle(UINT message);

 private:
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

// While the installer replaces the app, the old one must not start: its files
// would stay in use. The installer opens the new one then. Returns whether that
// is so. If it is the installer that starts the app, that is in |arguments|,
// and it goes away from there.
//
// The library of Flutter may be missing right then, so nothing here may use it.
bool IsBeingReplaced(std::vector<std::string>* arguments);

#endif  // RUNNER_UPDATES_H_
