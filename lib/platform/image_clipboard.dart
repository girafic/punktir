import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../format/document_edit.dart';
import '../render/png_export.dart';

/// Images on the clipboard of the system. Flutter itself only handles text
/// there.
///
/// The counterpart is in the launcher of every platform, on Windows in
/// `image_clipboard.cpp`, on Android in `MainActivity.kt`.
abstract final class ImageClipboard {
  static const MethodChannel channel = MethodChannel('punktir/clipboard');

  /// Puts [png] there. `false` if the system does not accept it.
  static Future<bool> write(Uint8List png) async {
    final values = <String, Object>{'png': png};
    if (defaultTargetPlatform == TargetPlatform.windows) {
      // Many programs only read bitmaps there.
      final pixels = await Pixels.decode(png, longest: kMaxPngSide.toInt());
      if (pixels != null) values['dib'] = dibOf(pixels);
    }
    return await invoke<bool>('write', values) ?? false;
  }

  /// The image from there in a format that Penpot accepts, otherwise `null`.
  static Future<Uint8List?> read() async {
    final bytes = await invoke<Uint8List>('read');
    if (bytes == null || bytes.isEmpty) return null;
    if (ImageAsset.formatOf(bytes) != null) return bytes;
    try {
      final codec = await ui.instantiateImageCodec(
        isDib(bytes) ? bmpOf(bytes) : bytes,
      );
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return data == null ? null : Uint8List.sublistView(data);
    } on Object {
      return null;
    }
  }

  /// `null` if the system does not know [method], or if it did not work.
  static Future<T?> invoke<T>(String method, [Object? values]) async {
    try {
      return await channel.invokeMethod<T>(method, values);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('Clipboard: $error');
      return null;
    }
  }
}

const int _bitFields = 3;
const int _headerV5 = 124;

/// [pixels] as `CF_DIBV5`, the name for bitmaps on the clipboard of Windows: a
/// BMP file without the file header, from bottom to top.
@visibleForTesting
Uint8List dibOf(Pixels pixels) {
  final Pixels(:rgba, :width, :height) = pixels;
  final result = Uint8List(_headerV5 + rgba.length);
  ByteData.sublistView(result)
    ..setUint32(0, _headerV5, Endian.little)
    ..setInt32(4, width, Endian.little)
    ..setInt32(8, height, Endian.little)
    ..setUint16(12, 1, Endian.little)
    ..setUint16(14, 32, Endian.little)
    ..setUint32(16, _bitFields, Endian.little)
    ..setUint32(20, rgba.length, Endian.little)
    ..setUint32(40, 0x00FF0000, Endian.little)
    ..setUint32(44, 0x0000FF00, Endian.little)
    ..setUint32(48, 0x000000FF, Endian.little)
    ..setUint32(52, 0xFF000000, Endian.little)
    // Color space “sRGB” and conversion as for images.
    ..setUint32(56, 0x73524742, Endian.little)
    ..setUint32(108, 4, Endian.little);
  final row = width * 4;
  for (var y = 0; y < height; y++) {
    var from = y * row;
    var to = _headerV5 + (height - 1 - y) * row;
    for (var x = 0; x < width; x++, from += 4, to += 4) {
      final alpha = rgba[from + 3];
      // Programs without opacity show transparent parts white this way instead
      // of black.
      result[to] = alpha == 0 ? 0xFF : rgba[from + 2];
      result[to + 1] = alpha == 0 ? 0xFF : rgba[from + 1];
      result[to + 2] = alpha == 0 ? 0xFF : rgba[from];
      result[to + 3] = alpha;
    }
  }
  return result;
}

/// Whether [bytes] are a bitmap from the clipboard of Windows. The length of
/// its header comes first.
@visibleForTesting
bool isDib(Uint8List bytes) =>
    bytes.length > 40 &&
    const [
      40,
      108,
      _headerV5,
    ].contains(ByteData.sublistView(bytes).getUint32(0, Endian.little));

/// Turns [dib] into a BMP file.
@visibleForTesting
Uint8List bmpOf(Uint8List dib) {
  final header = ByteData.sublistView(dib);
  final size = header.getUint32(0, Endian.little);
  final bits = header.getUint16(14, Endian.little);
  final compression = header.getUint32(16, Endian.little);
  final used = header.getUint32(32, Endian.little);
  // With the short header, the color masks come after it.
  final masks = size == 40 && compression == _bitFields ? 12 : 0;
  final palette = used > 0
      ? used
      : bits <= 8
      ? 1 << bits
      : 0;
  final result = Uint8List(14 + dib.length)
    ..[0] = 0x42
    ..[1] = 0x4D
    ..setRange(14, 14 + dib.length, dib);
  ByteData.sublistView(result)
    ..setUint32(2, result.length, Endian.little)
    ..setUint32(10, 14 + size + masks + palette * 4, Endian.little);
  return result;
}
