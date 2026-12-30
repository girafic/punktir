import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show listEquals;

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'shape.dart';
import 'shape_map.dart';

/// Immutable state of a page.
class PenpotPage {
  PenpotPage({
    required this.fileId,
    required this.meta,
    required Map<String, Shape> objects,
  }) : objects = ShapeMap(objects),
       metaChanged = false,
       _revisions = const {},
       _glide = null;

  PenpotPage._(
    PenpotPage from,
    this.meta,
    this.metaChanged,
    this.objects,
    this._revisions, [
    this._glide,
  ]) : fileId = from.fileId;

  static int _counter = 0;

  final String fileId;

  /// Content of `pages/<id>.json`: name, background, guides, flows.
  final Json meta;
  final bool metaChanged;
  final ShapeMap objects;

  /// Revision per child of the page root. The counter keeps running globally,
  /// so that a number belongs to exactly one content forever. After an undo,
  /// the old cache entry therefore fits again.
  final Map<String, int> _revisions;

  final ({PageGlide glide, Offset way})? _glide;

  late final String id = meta['id'] as String;
  late final String name = meta['name'] as String? ?? tr('Page');
  late final String? background =
      (meta['background'] ?? asJson(meta['options'])?['background']) as String?;

  Shape? operator [](String id) => objects[id];

  Shape get root => objects[kRootId]!;

  /// Shapes that did not exist in [before] or were different there.
  Iterable<Shape> changedSince(PenpotPage before) =>
      objects.changedSince(before.objects);

  /// Shapes from [before] that no longer exist here.
  Iterable<Shape> goneSince(PenpotPage before) => before.objects
      .changedSince(objects)
      .where((shape) => !objects.containsKey(shape.id));

  /// What has moved as a whole since [before] and how far, if nothing else is
  /// different. `null` if that takes a comparison.
  ({PageGlide glide, Offset way})? glideSince(PenpotPage before) {
    for (final known in [_glide, before._glide]) {
      if (known == null) continue;
      final glide = known.glide;
      final (now, was) = (glide._wayOf(this), glide._wayOf(before));
      if (now != null && was != null) return (glide: glide, way: now - was);
    }
    return null;
  }

  /// This page with [roots] and everything in them moved by [way], if it came
  /// about by moving exactly them. That costs nothing, no matter how many there
  /// are.
  PenpotPage? glidedOn(List<String> roots, Offset way) => switch (_glide) {
    final last? when listEquals(last.glide.roots, roots) => last.glide.by(
      last.way + way,
    ),
    _ => null,
  };

  /// Whether [shape] was only moved since [before], together with what it is
  /// in.
  bool movedAlong(Shape shape, PenpotPage before) {
    final old = before[shape.id];
    final (whole, oldWhole) = (this[shape.parentId], before[shape.parentId]);
    if (old == null || whole == null || oldWhole == null) return false;
    final (way, other) = (shape.movedSince(old), whole.movedSince(oldWhole));
    return way != null &&
        other != null &&
        (way - other).distanceSquared < 1e-12;
  }

  int revisionOf(String rootChildId) => _revisions[rootChildId] ?? 0;

  PenpotPage withShapes(Map<String, Shape> changed) =>
      withChanges(changed: changed);

  PenpotPage withChanges({
    Map<String, Shape> changed = const {},
    Set<String> removed = const {},
    Json? meta,
  }) {
    if (changed.isEmpty && removed.isEmpty && meta == null) return this;
    final next = objects.replaced(changed, removed);
    final revisions = {..._revisions};
    final revision = ++_counter;
    for (final MapEntry(key: id, value: shape) in changed.entries) {
      // Then what it is in stands for it too.
      final isInside =
          shape.parentId != kRootId && changed.containsKey(shape.parentId);
      if (!isInside) revisions[rootChildOf(id, next)] = revision;
      // When something moves into a board, its old home changes too.
      final old = objects[id];
      if (old != null && !(isInside && old.parentId == shape.parentId)) {
        revisions[rootChildOf(id, objects)] = revision;
      }
    }
    for (final id in removed) {
      revisions[rootChildOf(id, objects)] = revision;
    }
    return PenpotPage._(
      this,
      meta ?? this.meta,
      metaChanged || meta != null,
      next,
      revisions,
    );
  }

  /// Only [ids] and what lies in them, as if it were directly on the page. The
  /// shapes are the same, so they know their real parents. For showing, not for
  /// changing.
  PenpotPage only(Set<String> ids) {
    final order = <String>[];
    void visit(Shape parent) {
      for (final id in parent.children) {
        if (ids.contains(id)) {
          order.add(id);
        } else if (objects[id] case final child?) {
          visit(child);
        }
      }
    }

    visit(root);
    return PenpotPage._(
      this,
      meta,
      metaChanged,
      ShapeMap({
        kRootId: root.patched({'shapes': order}),
        for (final id in order)
          for (final shape in subtreeOf(id)) shape.id: shape,
      }),
      {for (final id in order) id: revisionOf(rootChildOf(id, objects))},
    );
  }

  /// Topmost ancestor below the page root, as far as it exists here.
  static String rootChildOf(String id, Map<String, Shape> objects) {
    var current = id;
    while (true) {
      final parent = objects[current]?.parentId;
      if (parent == null ||
          parent == kRootId ||
          parent == current ||
          !objects.containsKey(parent)) {
        return current;
      }
      current = parent;
    }
  }

  /// Children in painting order, from back to front.
  ///
  /// In layouts, Penpot paints in flow direction, and without `reverse` that
  /// runs from the top entry of the layer list to the bottom one. The z-index
  /// of the child counts before that.
  List<String> paintOrderOf(Shape parent) {
    if (!parent.hasLayout) return parent.children;
    final direction = parent.json['layoutFlexDir'];
    final forward =
        parent.isFlex &&
        (direction == 'row-reverse' || direction == 'column-reverse');
    final ordered = forward
        ? parent.children
        : parent.children.reversed.toList();
    double depth(String id) =>
        doubleOr(objects[id]?.json['layoutItemZIndex'], 0);
    if (ordered.every((id) => depth(id) == 0)) return ordered;
    final indices = [for (var i = 0; i < ordered.length; i++) i]
      ..sort((a, b) {
        final byDepth = depth(ordered[a]).compareTo(depth(ordered[b]));
        return byDepth == 0 ? a.compareTo(b) : byDepth;
      });
    return [for (final i in indices) ordered[i]];
  }

  /// Ancestors from the inside out, without the page root.
  Iterable<Shape> ancestorsOf(String id) sync* {
    var shape = objects[id];
    while (shape != null && !shape.isRoot && shape.parentId != kRootId) {
      final parent = objects[shape.parentId];
      if (parent == null || identical(parent, shape)) return;
      yield parent;
      shape = parent;
    }
  }

  /// The shape itself and everything below it.
  Iterable<Shape> subtreeOf(String id) sync* {
    final open = [id];
    while (open.isNotEmpty) {
      final shape = objects[open.removeLast()];
      if (shape == null) continue;
      yield shape;
      open.addAll(shape.children.reversed);
    }
  }
}

/// Shapes of a page that move as a whole. While thousands of them are being
/// dragged, a step only remembers how far, and every shape is moved when
/// somebody asks for it.
class PageGlide {
  /// [roots] with everything in them.
  PageGlide(this.origin, this.roots)
    : ids = switch (origin._glide?.glide) {
        // Often the same are moved several times in a row.
        final last? when listEquals(last.roots, roots) => last.ids,
        _ => {
          for (final root in roots)
            for (final shape in origin.subtreeOf(root)) shape.id,
        },
      };

  final PenpotPage origin;
  final List<String> roots;
  final Set<String> ids;

  /// [origin] with the shapes moved by [way].
  PenpotPage by(Offset way) {
    final revision = ++PenpotPage._counter;
    return PenpotPage._(
      origin,
      origin.meta,
      origin.metaChanged,
      origin.objects.glided(ids, way),
      {
        ...origin._revisions,
        for (final root in roots)
          PenpotPage.rootChildOf(root, origin.objects): revision,
      },
      (glide: this, way: way),
    );
  }

  /// [page], together with the knowledge that it only differs from [origin] in
  /// [way]. If that is not so, it stays as it is.
  PenpotPage recognized(PenpotPage page, Offset way) {
    var (moved, compared) = (0, 0);
    bool fits(Shape shape) {
      final old = origin[shape.id];
      if (old == null) return false;
      final isMoved = ids.contains(shape.id);
      if (isMoved) moved++;
      final own = isMoved ? way : Offset.zero;
      if (shape.movedSince(old) case final known?) {
        return (known - own).distanceSquared < 1e-12;
      }
      // Worked out once more, that is the same content in another object. Only
      // the topmost shapes and what they are in.
      return ++compared <= 20 &&
          sameJson(
            shape.json,
            old.translated(own.dx, own.dy).json,
            within: 1e-6,
          );
    }

    final isKnown =
        identical(page.meta, origin.meta) &&
        page.objects.length == origin.objects.length &&
        page.objects.changedSince(origin.objects).every(fits) &&
        (moved == ids.length || way == Offset.zero);
    return isKnown
        ? PenpotPage._(
            page,
            page.meta,
            page.metaChanged,
            page.objects,
            page._revisions,
            (glide: this, way: way),
          )
        : page;
  }

  Offset? _wayOf(PenpotPage page) => identical(page, origin)
      ? Offset.zero
      : identical(page._glide?.glide, this)
      ? page._glide!.way
      : null;
}

class PenpotDocument {
  PenpotDocument({
    required this.name,
    required this.pages,
    required this.entries,
    required this.mediaToObject,
  });

  final String name;
  final List<PenpotPage> pages;

  /// All entries of the ZIP the way they were read, without the shapes. Those
  /// know their own, see [Shape.entry].
  final Map<String, Uint8List> entries;

  /// Media ID from fills → path of the binary file under `objects/`.
  final Map<String, String> mediaToObject;

  /// IDs that copies of components refer to, across all pages.
  late final Set<String> referencedShapes = {
    for (final page in pages)
      for (final shape in page.objects.having(ShapeTrait.reference))
        shape.json['shapeRef'] as String,
  };

  /// Content of the JSON entry [path], `null` if it does not exist.
  Json? jsonOf(String path) => switch (entries[path]) {
    final bytes? => asJson(decodeJson(bytes)),
    null => null,
  };

  /// Current state of [page].
  PenpotPage latest(PenpotPage page) =>
      pages.firstWhere((p) => p.id == page.id && p.fileId == page.fileId);

  /// File in the package that this is about. Others are libraries that came
  /// along.
  String get mainFileId => pages.first.fileId;

  /// Name of a file in the package.
  String fileName(String fileId) {
    if (fileId == mainFileId) return name;
    final entry = entries['files/$fileId.json'];
    final json = entry == null ? null : asJson(decodeJson(entry));
    return json?['name'] as String? ?? tr('Library');
  }

  /// Whether a main component is in the library of the file.
  bool hasComponent(String fileId, String componentId) {
    final entry = entries['files/$fileId/components/$componentId.json'];
    if (entry == null) return false;
    return asJson(decodeJson(entry))?['deleted'] != true;
  }

  /// Whether the file was already written with the migration [name]. Penpot
  /// catches up on everything before that when importing.
  bool hasMigration(String fileId, String name) {
    final entry = entries['files/$fileId.json'];
    final json = entry == null ? null : asJson(decodeJson(entry));
    return asStringList(json?['migrations']).contains(name);
  }

  /// Name of a typography from the library of the file. `null` if it comes from
  /// another file.
  String? typographyName(String fileId, String typographyId) {
    final entry = entries['files/$fileId/typographies/$typographyId.json'];
    return entry == null ? null : asJson(decodeJson(entry))?['name'] as String?;
  }

  PenpotDocument withPage(PenpotPage page) => copyWith(
    pages: [
      for (final p in pages)
        p.id == page.id && p.fileId == page.fileId ? page : p,
    ],
  );

  PenpotDocument copyWith({
    String? name,
    List<PenpotPage>? pages,
    Map<String, Uint8List>? entries,
    Map<String, String>? mediaToObject,
  }) => PenpotDocument(
    name: name ?? this.name,
    pages: pages ?? this.pages,
    entries: entries ?? this.entries,
    mediaToObject: mediaToObject ?? this.mediaToObject,
  );
}
