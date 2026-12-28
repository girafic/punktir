#ifndef RUNNER_IMAGE_CLIPBOARD_H_
#define RUNNER_IMAGE_CLIPBOARD_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>

// Counterpart of lib/platform/image_clipboard.dart: images on the clipboard.
// |window| owns it as long as the app puts something there.
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateImageClipboard(flutter::BinaryMessenger* messenger, HWND window);

#endif  // RUNNER_IMAGE_CLIPBOARD_H_
