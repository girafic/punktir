import 'dart:ffi';
import 'dart:io';

/// The code from `native/`. On Apple devices it is in the app itself. Throws an
/// [ArgumentError] where it is missing.
DynamicLibrary openNativeLibrary() => Platform.isMacOS || Platform.isIOS
    ? DynamicLibrary.process()
    : DynamicLibrary.open(
        Platform.isWindows ? 'pp_native.dll' : 'libpp_native.so',
      );
