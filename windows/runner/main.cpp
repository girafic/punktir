#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "handover.h"
#include "updates.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  if (IsBeingReplaced(&command_line_arguments)) {
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  // If the app is already running, files open there.
  StartTurn turn;
  if (HandOver(command_line_arguments)) {
    turn.Done();
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }
  MarkAsRunning();

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // Large enough for both sidebars, but never larger than the screen.
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1440, 900);
  RECT area = {};
  if (::SystemParametersInfoW(SPI_GETWORKAREA, 0, &area, 0)) {
    const double scale = ::GetDpiForSystem() / 96.0;
    const double width = (area.right - area.left) / scale;
    const double height = (area.bottom - area.top) / scale;
    size.width = static_cast<unsigned int>((std::min)(1440.0, width * 0.9));
    size.height = static_cast<unsigned int>((std::min)(900.0, height * 0.9));
    origin.x = static_cast<unsigned int>((width - size.width) / 2);
    origin.y = static_cast<unsigned int>((height - size.height) / 2);
  }
  if (!window.Create(L"Punktir", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  // From now on, others find this window. What they send waits for the loop.
  turn.Done();

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
