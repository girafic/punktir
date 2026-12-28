import 'dart:typed_data';
import 'dart:ui';

/// Image for a PDF.
sealed class PdfImage {
  const PdfImage(this.width, this.height);

  /// JPEG goes in unchanged. `null` if it is not suitable: no JPEG, colors
  /// separated for printing, or rotated by the camera.
  static PdfJpeg? jpeg(Uint8List bytes) {
    if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
    final data = ByteData.sublistView(bytes);
    var at = 2;
    while (at + 9 < bytes.length && bytes[at] == 0xFF) {
      final marker = bytes[at + 1];
      if (marker == 0xFF) {
        at++;
        continue;
      }
      final length = data.getUint16(at + 2);
      if (marker == 0xE1 && _isTurned(data, at + 4, length - 2)) return null;
      final isFrame =
          marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isFrame) {
        // PDF knows the three usual kinds: baseline, extended, progressive.
        final components = bytes[at + 9];
        if (marker > 0xC2 ||
            bytes[at + 4] != 8 ||
            components != 1 && components != 3) {
          return null;
        }
        return PdfJpeg(
          bytes,
          width: data.getUint16(at + 7),
          height: data.getUint16(at + 5),
          isGray: components == 1,
        );
      }
      if (marker == 0xDA) return null;
      at += 2 + length;
    }
    return null;
  }

  /// Whether the EXIF data from [start] on names a different orientation.
  static bool _isTurned(ByteData data, int start, int length) {
    if (length < 14 || start + length > data.lengthInBytes) return false;
    if (data.getUint32(start) != 0x45786966) return false;
    final tiff = start + 6;
    final endian = data.getUint16(tiff) == 0x4949 ? Endian.little : Endian.big;
    final end = start + length;
    final directory = tiff + data.getUint32(tiff + 4, endian);
    if (directory + 2 > end) return false;
    for (var i = 0; i < data.getUint16(directory, endian); i++) {
      final entry = directory + 2 + i * 12;
      if (entry + 12 > end) return false;
      if (data.getUint16(entry, endian) == 0x0112) {
        return data.getUint16(entry + 8, endian) > 1;
      }
    }
    return false;
  }

  final int width;
  final int height;
}

class PdfJpeg extends PdfImage {
  const PdfJpeg(
    this.bytes, {
    required int width,
    required int height,
    required this.isGray,
  }) : super(width, height);

  final Uint8List bytes;
  final bool isGray;
}

/// Red, green, blue and opacity per pixel, the colors independent of it.
class PdfPixels extends PdfImage {
  const PdfPixels(
    this.rgba,
    super.width,
    super.height, {
    this.window = const Rect.fromLTWH(0, 0, 1, 1),
  });

  /// Nothing visible.
  static final PdfPixels empty = PdfPixels(Uint8List(0), 0, 0);

  final Uint8List rgba;

  /// Part of the area covered by the pixels. The rest is empty.
  final Rect window;
}
