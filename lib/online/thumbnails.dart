import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';

import '../format/document_edit.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'penpot_client.dart';
import 'versions.dart';

/// What goes into the thumbnail of a file.
typedef ThumbnailSource = ({PenpotDocument document, Rect area});

/// The same as long as its images are missing.
typedef ThumbnailPage = ({PenpotPage page, Rect area, Set<String> images});

extension ThumbnailCommands on PenpotClient {
  /// The page from which Penpot's dashboard draws the thumbnail of a file: the
  /// board chosen for it or the whole first page. `null` if nothing is visible
  /// on it.
  Future<ThumbnailSource?> thumbnailSource(String fileId) async {
    final text = await thumbnailInTransit(fileId);
    // A separate isolate is not worthwhile for a small text.
    final content = text.length < 100000
        ? readThumbnail(text, fileId)
        : await compute(_read, (text, fileId));
    return content == null ? null : withImages(content);
  }

  /// The components on the cards of the libraries of a team, by their ID.
  Future<Map<String, ThumbnailPage>> librarySamples(String teamId) async {
    final text = await librariesInTransit(teamId);
    return text.length < 100000
        ? readSamples(text)
        : compute(readSamples, text);
  }

  /// With the images that are needed for drawing.
  Future<ThumbnailSource> withImages(ThumbnailPage content) async {
    final images = await imagesFor(content.images);
    return (
      area: content.area,
      document: PenpotDocument(
        name: '',
        pages: [content.page],
        entries: {
          for (final MapEntry(:key, :value) in images.entries)
            imagePath(key): value,
        },
        mediaToObject: {for (final id in images.keys) id: imagePath(id)},
      ),
    );
  }
}

ThumbnailPage? _read((String text, String fileId) source) =>
    readThumbnail(source.$1, source.$2);

/// Reads what the server answers to `get-file-data-for-thumbnail`.
@visibleForTesting
ThumbnailPage? readThumbnail(String text, String fileId) {
  final page = asJson(fromFileTransit(asJson(jsonDecode(text))?['~:page']));
  final objects = asJson(page?['objects']);
  if (page == null || objects == null || objects.isEmpty) return null;
  final shapes = {
    for (final MapEntry(:key, :value) in objects.entries)
      if (asJson(value) case final json?) key: Shape(json),
  };
  // With a chosen board, the server only sends what is in it.
  final boardId = page['thumbnailFrameId'] as String?;
  final id = '${page['id']}';
  if (shapes[kRootId] == null) {
    final root = blankPage(fileId: fileId, id: id, name: '', index: 0).root;
    shapes[kRootId] = Shape({
      ...root.json,
      'shapes': [?boardId],
    });
  }
  final result = PenpotPage(
    fileId: fileId,
    meta: {...page, 'id': id, 'index': 0}..remove('objects'),
    objects: shapes,
  );
  final shown = [
    for (final child in boardId == null ? result.root.children : [boardId])
      if (shapes[child] case final shape? when !shape.hidden) shape,
  ];
  if (shown.isEmpty) return null;
  final bounds = Shape.boundsOf([for (final shape in shown) ...shape.points]);
  if (!bounds.isFinite || bounds.longestSide <= 0) return null;
  return (
    page: result,
    area: thumbnailArea(bounds),
    images: {for (final shape in shapes.values) ...imagesIn(shape.json)},
  );
}

/// Reads what the server answers to `get-team-shared-files`.
@visibleForTesting
Map<String, ThumbnailPage> readSamples(String text) {
  final result = <String, ThumbnailPage>{};
  final answer = jsonDecode(text);
  // They come as a set, and that has a tag of its own in Transit.
  final files = asJson(answer)?['~#set'] ?? answer;
  for (final raw in files is List ? files : const <Object?>[]) {
    final summary = asJson(fromFileTransit(asJson(raw)?['~:library-summary']));
    final fileId = '${fromFileTransit(asJson(raw)?['~:id'])}';
    for (final item in asJsonList(asJson(summary?['components'])?['sample'])) {
      final main = '${item['mainInstanceId']}';
      final shapes = {
        for (final MapEntry(:key, :value)
            in (asJson(item['objects']) ?? const {}).entries)
          if (asJson(value) case final json?) key: Shape(json),
      };
      final shape = shapes[main];
      if (shape == null) continue;
      final bounds = Shape.boundsOf(shape.points);
      if (!bounds.isFinite || bounds.longestSide <= 0) continue;
      final blank = blankPage(
        fileId: fileId,
        id: '$main-page',
        name: '',
        index: 0,
      );
      result['${item['id']}'] = (
        page: PenpotPage(
          fileId: fileId,
          meta: blank.meta,
          objects: {
            ...shapes,
            // Where it is in its file does not matter here.
            main: Shape({
              ...shape.json,
              'parentId': kRootId,
              'frameId': kRootId,
            }),
            kRootId: Shape({
              ...blank.root.json,
              'shapes': [main],
            }),
          },
        ),
        area: Rect.fromCenter(
          center: bounds.center,
          width: bounds.longestSide,
          height: bounds.longestSide,
        ),
        images: {for (final part in shapes.values) ...imagesIn(part.json)},
      );
    }
  }
  return result;
}

/// Extends [bounds] to the aspect ratio of the thumbnails.
Rect thumbnailArea(Rect bounds) {
  const ratio = 3 / 2;
  final width = math.max(bounds.width, bounds.height * ratio);
  return Rect.fromCenter(
    center: bounds.center,
    width: width,
    height: width / ratio,
  );
}
