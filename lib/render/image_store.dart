import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../format/document_edit.dart';

/// Decodes images from the package and embedded SVG as soon as they are needed
/// for the first time.
class ImageStore {
  ImageStore({required this.onLoaded});

  /// Anything larger than useful on the canvas would waste memory, on tablets
  /// in particular.
  static const int maxDimension = 2048;

  final void Function(String mediaId) onLoaded;

  Map<String, Uint8List> _entries = const {};
  Map<String, String> _paths = const {};
  final Map<String, ui.Image> _images = {};
  final Map<String, PictureInfo> _pictures = {};
  final Map<String, Future<void>> _loading = {};
  int _generation = 0;

  /// `true` if it is a different package than before.
  bool attach(
    Map<String, Uint8List> entries,
    Map<String, String> mediaToObject,
  ) {
    if (identical(entries, _entries)) return false;
    // If something was only added, a new image for example, the loaded ones
    // stay valid.
    final grown =
        _images.isNotEmpty &&
        _images.keys.every(
          (id) => identical(entries[mediaToObject[id]], _entries[_paths[id]]),
        );
    if (!grown) clear();
    _entries = entries;
    _paths = mediaToObject;
    return !grown;
  }

  /// The image, or `null` as long as it is still being loaded or is missing.
  ui.Image? operator [](String mediaId) {
    final image = _images[mediaId];
    if (image == null) unawaited(_request(mediaId));
    return image;
  }

  /// Identifier of embedded SVG, it has no media ID.
  static String svgKey(String markup) => '$_svgPrefix$markup';
  static const String _svgPrefix = 'svg:';

  ui.Picture? svg(String markup) {
    final key = svgKey(markup);
    final picture = _pictures[key];
    if (picture == null) unawaited(_request(key));
    return picture?.picture;
  }

  /// Done when all images are there or it is certain that they are missing.
  Future<void> load(Iterable<String> mediaIds) =>
      Future.wait(mediaIds.map(_request));

  Future<void> _request(String mediaId) => _loading.putIfAbsent(
    mediaId,
    () => mediaId.startsWith(_svgPrefix)
        ? _loadSvg(mediaId, _generation)
        : _load(mediaId, _generation),
  );

  Future<void> _loadSvg(String key, int generation) async {
    try {
      final loader = SvgStringLoader(key.substring(_svgPrefix.length));
      final picture = await vg.loadPicture(loader, null, clipViewbox: false);
      if (generation != _generation) {
        picture.picture.dispose();
        return;
      }
      _pictures[key] = picture;
      onLoaded(key);
    } on Object catch (error) {
      debugPrint('Embedded SVG cannot be read: $error');
    }
  }

  Future<void> _load(String mediaId, int generation) async {
    final bytes = _entries[_paths[mediaId]];
    if (bytes == null) return;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (width, height) {
          final longest = width > height ? width : height;
          if (longest <= maxDimension) return const ui.TargetImageSize();
          return width >= height
              ? const ui.TargetImageSize(width: maxDimension)
              : const ui.TargetImageSize(height: maxDimension);
        },
      );
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      if (generation != _generation) {
        image.dispose();
        return;
      }
      _images[mediaId] = image;
      onLoaded(mediaId);
    } on Object catch (error) {
      // SVG media and broken images: the placeholder stays.
      debugPrint('Image $mediaId cannot be decoded: $error');
    }
  }

  /// Whatever is needed again gets decoded again.
  void clear() {
    _generation++;
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    for (final picture in _pictures.values) {
      picture.picture.dispose();
    }
    _pictures.clear();
    _loading.clear();
  }

  void dispose() => clear();
}

/// Reads type and size of an image. `null` if Penpot does not accept it or it
/// cannot be decoded.
Future<ImageAsset?> readImage(String name, Uint8List bytes) async {
  final format = ImageAsset.formatOf(bytes);
  if (format == null) return null;
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final image = ImageAsset(
      name: name,
      bytes: bytes,
      mimeType: format.$1,
      width: descriptor.width,
      height: descriptor.height,
    );
    descriptor.dispose();
    buffer.dispose();
    return image;
  } on Object {
    return null;
  }
}
