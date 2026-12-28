import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import '../l10n/l10n.dart';
import '../platform/native_library.dart';

/// Answers a call from JavaScript. Both are JSON.
typedef JsHost = String Function(String name, String arguments);

typedef _HostNative =
    Pointer<Uint8> Function(Int64 id, Pointer<Uint8> name, Pointer<Uint8> args);

/// The functions from `native/pp_js.h`.
class _Native {
  _Native(DynamicLibrary library)
    : alloc = library
          .lookupFunction<
            Pointer<Uint8> Function(Size),
            Pointer<Uint8> Function(int)
          >('pp_js_alloc'),
      free = library
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('pp_js_free'),
      length = library
          .lookupFunction<
            Size Function(Pointer<Uint8>),
            int Function(Pointer<Uint8>)
          >('pp_js_length', isLeaf: true),
      open = library
          .lookupFunction<
            Pointer<Void> Function(
              Int64,
              Pointer<NativeFunction<_HostNative>>,
              Pointer<Uint8>,
              Size,
              Pointer<Pointer<Uint8>>,
            ),
            Pointer<Void> Function(
              int,
              Pointer<NativeFunction<_HostNative>>,
              Pointer<Uint8>,
              int,
              Pointer<Pointer<Uint8>>,
            )
          >('pp_js_new'),
      close = library
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('pp_js_close'),
      eval = library
          .lookupFunction<
            Pointer<Uint8> Function(
              Pointer<Void>,
              Pointer<Uint8>,
              Pointer<Uint8>,
              Int64,
            ),
            Pointer<Uint8> Function(
              Pointer<Void>,
              Pointer<Uint8>,
              Pointer<Uint8>,
              int,
            )
          >('pp_js_eval'),
      send = library
          .lookupFunction<
            Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint8>, Int64),
            Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint8>, int)
          >('pp_js_send');

  static final _Native instance = _Native(openNativeLibrary());

  final Pointer<Uint8> Function(int size) alloc;
  final void Function(Pointer<Void> memory) free;
  final int Function(Pointer<Uint8> text) length;
  final Pointer<Void> Function(
    int id,
    Pointer<NativeFunction<_HostNative>> host,
    Pointer<Uint8> prelude,
    int memoryLimit,
    Pointer<Pointer<Uint8>> error,
  )
  open;
  final void Function(Pointer<Void> js) close;
  final Pointer<Uint8> Function(
    Pointer<Void> js,
    Pointer<Uint8> code,
    Pointer<Uint8> file,
    int milliseconds,
  )
  eval;
  final Pointer<Uint8> Function(
    Pointer<Void> js,
    Pointer<Uint8> message,
    int milliseconds,
  )
  send;

  Pointer<Uint8> toNative(String text) {
    final bytes = utf8.encode(text);
    final memory = alloc(bytes.length + 1);
    memory.asTypedList(bytes.length + 1)
      ..setAll(0, bytes)
      ..[bytes.length] = 0;
    return memory;
  }

  String toDart(Pointer<Uint8> text) => utf8.decode(
    Uint8List.sublistView(text.asTypedList(length(text))),
    allowMalformed: true,
  );

  /// Reads a text and frees it.
  String? take(Pointer<Uint8> text) {
    if (text == nullptr) return null;
    final result = toDart(text);
    free(text.cast());
    return result;
  }
}

class JsException implements Exception {
  const JsException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A JavaScript environment for a plugin, without network, files and windows.
/// The [JsHost] decides what it can do to the outside.
class JsEngine {
  /// [prelude] is an expression, see `assets/plugins/penpot.js`.
  JsEngine({
    required String prelude,
    required this.host,
    int memoryLimit = 512 << 20,
  }) {
    _open[_id] = this;
    final code = _native.toNative(prelude);
    final error = _native.alloc(sizeOf<Pointer<Uint8>>()).cast<Pointer<Uint8>>()
      ..value = nullptr;
    _js = _native.open(
      _id,
      _callback.nativeFunction,
      code,
      memoryLimit,
      error,
    );
    final problem = _native.take(error.value);
    _native
      ..free(code.cast())
      ..free(error.cast());
    if (_js == nullptr) {
      _open.remove(_id);
      throw JsException(problem ?? tr('JavaScript does not start.'));
    }
  }

  static final _Native _native = _Native.instance;
  static final Map<int, JsEngine> _open = {};
  static int _last = 0;

  static final NativeCallable<_HostNative> _callback =
      NativeCallable<_HostNative>.isolateLocal(_call)..keepIsolateAlive = false;

  static Pointer<Uint8> _call(
    int id,
    Pointer<Uint8> name,
    Pointer<Uint8> args,
  ) {
    final engine = _open[id];
    if (engine == null) return nullptr;
    return _native.toNative(
      engine.host(_native.toDart(name), _native.toDart(args)),
    );
  }

  final int _id = ++_last;
  final JsHost host;
  late Pointer<Void> _js;

  bool get isClosed => _js == nullptr;

  /// Runs [code]. `null` if everything went well, otherwise the error. After
  /// [limit] it stops.
  String? run(
    String code, {
    String file = 'plugin.js',
    Duration limit = const Duration(seconds: 20),
  }) {
    final text = _native.toNative(code);
    final name = _native.toNative(file);
    final error = _native.eval(_js, text, name, limit.inMilliseconds);
    _native
      ..free(text.cast())
      ..free(name.cast());
    return _native.take(error);
  }

  /// Sends [message] to the function from the prelude.
  String? send(
    Object message, {
    Duration limit = const Duration(seconds: 20),
  }) {
    final text = _native.toNative(jsonEncode(message));
    final error = _native.send(_js, text, limit.inMilliseconds);
    _native.free(text.cast());
    return _native.take(error);
  }

  /// Not while something is still running in it.
  void close() {
    if (isClosed) return;
    _native.close(_js);
    _js = nullptr;
    _open.remove(_id);
  }
}
