import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../editor/svg_import.dart';
import '../format/document_edit.dart';
import '../format/penpot_package.dart';
import '../format/svg_document.dart';
import '../format/token_files.dart';
import '../l10n/l10n.dart';
import '../render/image_store.dart';
import 'desktop_window.dart';
import 'documents.dart';
import 'linked_images.dart';

class OpenedFile {
  const OpenedFile(this.name, this.bytes, {this.path});

  final String name;
  final Uint8List bytes;

  /// Where it is, if it can be overwritten there too.
  final String? path;
}

enum FileKind {
  penpot('Penpot', 'penpot', 'application/zip'),
  png('PNG image', 'png', 'image/png'),
  jpeg('JPEG image', 'jpg', 'image/jpeg'),
  webp('WebP image', 'webp', 'image/webp'),
  svg('SVG file', 'svg', 'image/svg+xml'),
  pdf('PDF file', 'pdf', 'application/pdf'),
  json('JSON file', 'json', 'application/json'),
  zip('ZIP archive', 'zip', 'application/zip');

  const FileKind(this._label, this.extension, this.mimeType);

  final String _label;
  String get label => tr(_label);
  final String extension;
  final String mimeType;
}

/// Opening and saving files, depending on the platform.
abstract final class FileGateway {
  static bool get _isMobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// Whether an opened file can be found again and overwritten where it is.
  static bool get keepsPlaces =>
      DesktopWindow.isSupported || Documents.isSupported;

  /// How a location appears in messages. On mobile devices, the way to it says
  /// nothing.
  static String shown(String path) =>
      _isMobile ? path.split('/').last : path;

  static Future<OpenedFile?> open() async {
    if (Documents.isSupported) {
      final paths = await Documents.pick(const [Documents.penpotType]);
      return paths.isEmpty ? null : openAt(paths.first);
    }
    // Android does not know the extension .penpot and would gray out every file
    // with a filter. The reader checks the content anyway.
    final group = _isMobile
        ? const XTypeGroup(label: 'Penpot')
        : const XTypeGroup(label: 'Penpot', extensions: ['penpot']);
    final file = await openFile(acceptedTypeGroups: [group]);
    return file == null ? null : _read(file);
  }

  /// Several at once, for the server.
  static Future<List<OpenedFile>> openPackages() async {
    if (Documents.isSupported) {
      final paths = await Documents.pick(const [
        Documents.penpotType,
        Documents.zipType,
      ], multiple: true);
      return [for (final path in paths) await openAt(path)];
    }
    return [
      for (final file in await openFiles(
        acceptedTypeGroups: [
          _isMobile
              ? const XTypeGroup(label: 'Penpot')
              : const XTypeGroup(
                  label: 'Penpot',
                  extensions: ['penpot', 'zip'],
                ),
        ],
      ))
        await _read(file),
    ];
  }

  /// Reads a file whose location is known already.
  static Future<OpenedFile> openAt(String path) async => Documents.isSupported
      ? OpenedFile(shown(path), await Documents.read(path), path: path)
      : await _read(XFile(path));

  // On Android the path is only a copy in the cache.
  static Future<OpenedFile> _read(XFile file) async => OpenedFile(
    file.name,
    await file.readAsBytes(),
    path: kIsWeb || _isMobile || file.path.isEmpty ? null : file.path,
  );

  /// Overwrites the file at [path].
  static Future<void> write(String path, Uint8List bytes) async =>
      Documents.isSupported
      ? await Documents.write(path, bytes)
      : await File(path).writeAsBytes(bytes, flush: true);

  static XTypeGroup get _images => XTypeGroup(
    label: tr('Images'),
    extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp'],
    mimeTypes: ['image/png', 'image/jpeg', 'image/gif', 'image/webp'],
    uniformTypeIdentifiers: ['public.image'],
  );

  static XTypeGroup get _graphics => XTypeGroup(
    label: tr('Images and SVG'),
    extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'svg'],
    mimeTypes: [
      'image/png',
      'image/jpeg',
      'image/gif',
      'image/webp',
      'image/svg+xml',
    ],
    uniformTypeIdentifiers: ['public.image', 'public.svg-image'],
  );

  static XTypeGroup get _fonts => XTypeGroup(
    label: tr('Fonts'),
    extensions: ['ttf', 'otf', 'woff', 'woff2'],
    // Android has no consistent identifier for fonts.
    mimeTypes: ['*/*'],
    uniformTypeIdentifiers: ['public.font', 'org.w3.woff2'],
  );

  /// Choose font files, empty when canceled.
  static Future<List<OpenedFile>> openFonts() async => [
    for (final file in await openFiles(acceptedTypeGroups: [_fonts]))
      OpenedFile(file.name, await file.readAsBytes()),
  ];

  /// Choose images, empty when canceled. What Penpot does not accept as an
  /// image throws a [PenpotFormatException].
  static Future<List<ImageAsset>> openImages({bool multiple = true}) async => [
    for (final file in await _pick(_images, multiple: multiple))
      await _readImage(file),
  ];

  static Future<List<XFile>> _pick(
    XTypeGroup group, {
    bool multiple = true,
  }) async {
    if (Documents.isSupported) {
      // Pictures are among the photos there, and those are not files.
      final paths = await Documents.pickImages(
        group.uniformTypeIdentifiers ?? const [],
        multiple: multiple,
        photos: tr('Photo library'),
        files: tr('Choose files'),
        cancel: tr('Cancel'),
      );
      return [for (final path in paths) XFile(path)];
    }
    if (multiple) return openFiles(acceptedTypeGroups: [group]);
    return [
      ?await openFile(acceptedTypeGroups: [group]),
    ];
  }

  /// Choose images and SVG files to insert, empty when canceled.
  static Future<({List<ImageAsset> images, List<SvgFile> svgs})>
  openGraphics() async =>
      _readGraphics(await _pick(_graphics));

  /// Like [openGraphics] for files whose location is known already.
  static Future<({List<ImageAsset> images, List<SvgFile> svgs})> graphicsAt(
    Iterable<String> paths,
  ) => _readGraphics([for (final path in paths) XFile(path)]);

  static Future<({List<ImageAsset> images, List<SvgFile> svgs})> _readGraphics(
    List<XFile> files,
  ) async {
    final images = <ImageAsset>[];
    final svgs = <SvgFile>[];
    for (final file in files) {
      final text = utf8.decode(await file.readAsBytes(), allowMalformed: true);
      if (SvgDocument.looksLike(text)) {
        svgs.add(
          await SvgFile.read(
            text,
            name: _title(file),
            decode: readImage,
            load: loadLinkedImage,
          ),
        );
      } else {
        images.add(await _readImage(file));
      }
    }
    return (images: images, svgs: svgs);
  }

  static XTypeGroup get _tokens => XTypeGroup(
    label: tr('Design tokens'),
    extensions: ['json', 'zip', 'penpot'],
    mimeTypes: ['application/json', 'application/zip'],
    uniformTypeIdentifiers: [
      'public.json',
      'public.zip-archive',
      'public.data',
    ],
  );

  /// JSON files with design tokens by their path, from a ZIP too. Empty when
  /// canceled.
  static Future<Map<String, String>> openTokens() async {
    final result = <String, String>{};
    for (final file in await openFiles(acceptedTypeGroups: [_tokens])) {
      final bytes = await file.readAsBytes();
      // A ZIP always starts with PK.
      if (bytes.length > 1 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
        result.addAll(tokenFilesIn(bytes));
      } else {
        result[file.name] = utf8.decode(bytes, allowMalformed: true);
      }
    }
    return result;
  }

  static bool get canOpenFolders => !kIsWeb && !_isMobile;

  /// Like [openTokens], but all JSON files of a folder.
  static Future<Map<String, String>> openTokenFolder() async {
    final path = await getDirectoryPath();
    if (path == null) return const {};
    final result = <String, String>{};
    await for (final entry in Directory(path).list(recursive: true)) {
      if (entry is! File || !entry.path.toLowerCase().endsWith('.json')) {
        continue;
      }
      final name = entry.path
          .substring(path.length)
          .replaceAll(r'\', '/')
          .replaceFirst(RegExp('^/+'), '');
      result[name] = utf8.decode(
        await entry.readAsBytes(),
        allowMalformed: true,
      );
    }
    return result;
  }

  static String _title(XFile file) =>
      file.name.replaceFirst(RegExp(r'\.[^.]+$'), '');

  static Future<ImageAsset> _readImage(XFile file) async =>
      await readImage(_title(file), await file.readAsBytes()) ??
      (throw PenpotFormatException(
        tr('“{0}” is not a PNG, JPEG, GIF or WebP.', [file.name]),
      ));

  /// Location for saving, or `null` when canceled.
  ///
  /// `getSaveLocation` only exists on the desktop. The iPad has dialogs of its
  /// own, one for the location of Penpot files and one for handing on
  /// everything else. On Android the file ends up in the documents folder of the
  /// app.
  static Future<String?> save(
    String name,
    Uint8List bytes, {
    FileKind kind = FileKind.penpot,
  }) {
    final ending = '.${kind.extension}';
    return saveAs(
      name.endsWith(ending) ? name : '$name$ending',
      bytes,
      type: XTypeGroup(label: kind.label, extensions: [kind.extension]),
      mimeType: kind.mimeType,
    );
  }

  /// The same for a [name] that already has the right extension.
  static Future<String?> saveAs(
    String name,
    Uint8List bytes, {
    XTypeGroup? type,
    String? mimeType,
  }) async {
    // Slashes in layer names would be folders otherwise.
    final fileName = name.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '-').trim();
    final file = XFile.fromData(bytes, name: fileName, mimeType: mimeType);
    if (kIsWeb) {
      await file.saveTo(fileName);
      return fileName;
    }
    if (Documents.isSupported) {
      if (fileName.endsWith('.${FileKind.penpot.extension}')) {
        return Documents.save(fileName, bytes);
      }
      return await Documents.share(fileName, bytes) ? fileName : null;
    }
    if (_isMobile) {
      final directory = await getApplicationDocumentsDirectory();
      final path = '${directory.path}/$fileName';
      await file.saveTo(path);
      return path;
    }
    final location = await getSaveLocation(
      suggestedName: fileName,
      acceptedTypeGroups: [?type],
    );
    if (location == null) return null;
    await file.saveTo(location.path);
    return location.path;
  }
}
