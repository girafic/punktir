import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/library.dart';
import 'components.dart';
import 'duplicate.dart';
import 'editor_controller.dart';
import 'layout_edit.dart';
import 'library_sync.dart';
import 'palette.dart';
import 'shape_factory.dart';
import 'structure.dart';
import 'text_edit.dart';
import 'variants.dart';

/// What is in the library of a file.
enum AssetKind {
  components('components', 'Components'),
  colors('colors', 'Colors'),
  typographies('typographies', 'Typographies');

  const AssetKind(this.folder, this._label);

  /// Folder in the package.
  final String folder;
  final String _label;
  String get label => tr(_label);
}

/// Edit the library of the open file: create, change and order colors and
/// typographies. Every change takes effect at once on everything that uses it.
class LibraryEditor {
  LibraryEditor(this._editor);

  final EditorController _editor;

  /// Font attributes of a typography.
  static const List<String> typographyKeys = [
    'fontId',
    'fontFamily',
    'fontVariantId',
    'fontSize',
    'fontWeight',
    'fontStyle',
    'lineHeight',
    'letterSpacing',
    'textTransform',
  ];

  String get _fileId => _editor.page!.fileId;

  List<LibraryItem> of(AssetKind kind) => switch (kind) {
    AssetKind.components => _editor.library.components,
    AssetKind.colors => _editor.library.colors,
    AssetKind.typographies => _editor.library.typographies,
  };

  LibraryItem? find(AssetKind kind, String id) =>
      of(kind).where((item) => item.id == id).firstOrNull;

  // --- Creating -------------------------------------------------------------

  /// Color or gradient, [paint] with `color`, `gradient` or `image` and
  /// `opacity`. Without a [name] it is named after its value.
  LibraryItem addColor(Json paint, {String? name, String path = ''}) =>
      _add(AssetKind.colors, tr('Create color'), {
        ..._splitName(
          name ??
              switch (asJson(paint['gradient'])?['type']) {
                null => '${paint['color'] ?? tr('Image')}',
                'radial' => 'Radial gradient',
                _ => 'Linear gradient',
              },
          path,
        ),
        'opacity': 1,
        ...paint,
      });

  /// Typography with the values of the selected texts, which refer to it
  /// afterwards. Without a selection or with mixed fonts, Penpot's defaults
  /// apply.
  LibraryItem addTypography({String? name, Json? attrs, String path = ''}) {
    final shown = attrs == null
        ? commonTextAttrs(_editor.selectedContents)
        : const <String, dynamic>{};
    final uniform = typographyKeys.every((key) => shown[key] != null);
    // Otherwise nothing would be left of a selection in the text editor.
    final linked = uniform && _editor.editingTextId == null;
    final values = {
      for (final key in typographyKeys) key: ?defaultTextAttrs[key],
      ...?attrs,
      if (uniform)
        for (final key in typographyKeys)
          key: switch (shown[key]) {
            final double value => textNumber(value),
            final value => '$value',
          },
    };
    return _editor.batch(tr('Create typography'), () {
      final item = _add(AssetKind.typographies, tr('Create typography'), {
        ..._splitName(name ?? _fontLabel(values), path),
        ...values,
      });
      if (linked) {
        _editor.formatText(tr('Text style'), typographyAttrs(item, _fileId));
      }
      return item;
    });
  }

  /// Name of the font with its style, Penpot names new typographies this way
  /// too.
  String _fontLabel(Json values) {
    final font = _editor.fonts['${values['fontId']}'];
    final variant = font?.variants
        .where((v) => v.id == values['fontVariantId'])
        .firstOrNull;
    return [font?.name ?? '${values['fontFamily']}', ?variant?.label].join(' ');
  }

  LibraryItem _add(AssetKind kind, String label, Json values) {
    final id = newId();
    final json = _stamped({...values, 'id': id});
    _write(label, {(kind, id): json});
    return LibraryItem(json);
  }

  LibraryItem? duplicate(AssetKind kind, LibraryItem item) =>
      kind == AssetKind.components
      ? null
      : _add(kind, tr('Duplicate {0}', [_nameOf(kind)]), item.json);

  // --- Changing -------------------------------------------------------------

  /// Replaces the value of a color. Name and folder stay.
  void updateColor(LibraryItem item, Json paint) {
    final next = {
      for (final MapEntry(:key, :value) in item.json.entries)
        if (!const ['color', 'gradient', 'image', 'opacity'].contains(key))
          key: value,
      'opacity': 1,
      ...paint,
    };
    if (sameJson(next, item.json)) return;
    _write(tr('Edit library color'), {
      (AssetKind.colors, item.id): _stamped(next),
    });
  }

  void updateTypography(LibraryItem item, Json attrs) {
    final next = {...item.json, ...attrs};
    if (sameJson(next, item.json)) return;
    _write(tr('Edit typography'), {
      (AssetKind.typographies, item.id): _stamped(next),
    });
  }

  /// Sets values that only exist on the entry, for example data of plugins.
  /// `null` removes one.
  void patch(AssetKind kind, LibraryItem item, Json attrs) =>
      _write(tr('Edit {0}', [_nameOf(kind)]), {
        (kind, item.id): {
          for (final MapEntry(:key, :value) in {
            ...item.json,
            ...attrs,
          }.entries)
            if (value != null) key: value,
        },
      });

  /// Renames an entry. What comes before the last slash is its folder.
  void rename(AssetKind kind, LibraryItem item, String name) {
    if (name.trim().isEmpty) return;
    if (kind == AssetKind.components) {
      _editor.renameComponent(item, name);
      return;
    }
    final split = _splitName(name, '');
    if (split['name'] == item.name && split['path'] == item.path) return;
    _write(tr('Rename {0}', [_nameOf(kind)]), {
      (kind, item.id): _stamped({...item.json, ...split}),
    });
  }

  /// Deletes colors and typographies. What uses them keeps its appearance.
  void delete(AssetKind kind, Iterable<LibraryItem> items) {
    if (kind == AssetKind.components || items.isEmpty) return;
    _write(tr('Delete {0}', [_nameOf(kind)]), {
      for (final item in items) (kind, item.id): null,
    });
  }

  // --- Components -----------------------------------------------------------

  /// Main components of [items] by page. Of variants it is the whole set.
  Map<PenpotPage, Set<String>> _rootsOf(Iterable<LibraryItem> items) {
    final roots = <PenpotPage, Set<String>>{};
    for (final item in items) {
      final main = _editor.mainOf(item);
      if (main == null) continue;
      final parent = main.page[main.shape.parentId];
      (roots[main.page] ??= {}).add(
        parent != null && parent.isVariantContainer ? parent.id : main.shape.id,
      );
    }
    return roots;
  }

  /// Deletes components and with them their main components, on whatever page
  /// those are. Copies stay.
  void deleteComponents(Iterable<LibraryItem> items) {
    final roots = _rootsOf(items);
    if (roots.isEmpty) return;
    _editor.replaceDocument(
      tr('Delete {0}', [_nameOf(AssetKind.components)]),
      (document) {
        var next = document;
        for (final MapEntry(key: page, value: ids) in roots.entries) {
          final doomed = {
            for (final id in ids)
              for (final shape in page.subtreeOf(id)) shape.id,
          };
          doomed.addAll(emptiedGroups(page, {...doomed}));
          next = withDeletedComponents(next, page, [
            for (final id in doomed)
              if (page[id] case final shape? when shape.isMainComponent) shape,
          ]).withPage(
            EditorController.settle(
              page,
              removeShapes(page, doomed, changed: unhuggedAround(page, {})),
            ),
          );
        }
        return next;
      },
    );
    // Something of it may have been selected.
    _editor.select([
      for (final shape in _editor.selectedShapes) shape.id,
    ]);
  }

  /// Creates components that start out like [items], beside their main
  /// components. Variants only exist in their set.
  void duplicateComponents(Iterable<LibraryItem> items) {
    final mains = [
      for (final item in items)
        if (item.json['variantId'] == null) ?_editor.mainOf(item),
    ];
    if (mains.isEmpty) return;
    _editor.replaceDocument(
      tr('Duplicate {0}', [_nameOf(AssetKind.components)]),
      (document) {
        var next = document;
        for (final (:page, :shape) in mains) {
          final now = next.latest(page);
          final copy = cloneShapes(
            now,
            source: now,
            originals: [shape],
            delta: Offset(shape.selrect.width + 50, 0),
            asMains: true,
          );
          next = withClonedComponents(
            next.withPage(EditorController.settle(now, copy.page)),
            copy.components,
          );
        }
        return next;
      },
    );
  }

  /// Whether [items] can become variants of one component, `null` if not and
  /// `false` if only their pages differ.
  bool? canCombine(Iterable<LibraryItem> items) {
    if (items.length < 2 ||
        items.any((item) => item.json['variantId'] != null)) {
      return null;
    }
    final pages = {for (final item in items) _editor.mainOf(item)?.page.id};
    return pages.length == 1 && pages.single != null;
  }

  void combine(Iterable<LibraryItem> items) {
    if (canCombine(items) != true) return;
    final MapEntry(key: page, value: ids) = _rootsOf(items).entries.single;
    _editor.replaceDocument(tr('Combine as variants'), (document) {
      final next = combineAsVariants(document, page, ids).document;
      return next.withPage(EditorController.settle(page, next.latest(page)));
    });
  }

  // --- Folder ---------------------------------------------------------------

  /// Moves [items] into the folder [name] within their current one.
  void group(AssetKind kind, Iterable<LibraryItem> items, String name) =>
      _move(tr('Group'), kind, {
        for (final item in items) item: [..._parts(item.path), ..._parts(name)],
      });

  /// Moves [items] into the folder [path], `''` is the top level.
  void moveTo(AssetKind kind, Iterable<LibraryItem> items, String path) =>
      _move(tr('Move to group'), kind, {
        for (final item in items) item: _parts(path),
      });

  /// Renames the folder [path]. This is only about its own name, not that of
  /// the folders around it.
  void renameGroup(AssetKind kind, String path, String name) {
    final depth = _parts(path).length;
    if (_parts(name).isEmpty) return;
    _move(tr('Rename group'), kind, {
      for (final item in inGroup(kind, path))
        item: [
          ..._parts(path).take(depth - 1),
          ..._parts(name),
          ..._parts(item.path).skip(depth),
        ],
    });
  }

  /// Dissolves the folder [path], its content moves up one level.
  void ungroup(AssetKind kind, String path) {
    final depth = _parts(path).length;
    _move(tr('Ungroup'), kind, {
      for (final item in inGroup(kind, path))
        item: [
          ..._parts(path).take(depth - 1),
          ..._parts(item.path).skip(depth),
        ],
    });
  }

  /// Everything in [path], also in folders inside it.
  List<LibraryItem> inGroup(AssetKind kind, String path) {
    final parts = _parts(path);
    return [
      for (final item in of(kind))
        if (_parts(item.path) case final own
            when own.length >= parts.length &&
                own.take(parts.length).join('/') == parts.join('/'))
          item,
    ];
  }

  void _move(
    String label,
    AssetKind kind,
    Map<LibraryItem, List<String>> folders,
  ) {
    final moved = {
      for (final MapEntry(key: item, value: parts) in folders.entries)
        if (parts.join(' / ') != _parts(item.path).join(' / '))
          item: parts.join(' / '),
    };
    if (moved.isEmpty) return;
    if (kind == AssetKind.components) {
      _editor.batch(label, () {
        for (final MapEntry(key: item, value: path) in moved.entries) {
          _editor.renameComponent(
            item,
            joinComponentName((path: path, name: item.name)),
          );
        }
      });
      return;
    }
    _write(label, {
      for (final MapEntry(key: item, value: path) in moved.entries)
        (kind, item.id): _stamped({...item.json, 'path': path}),
    });
  }

  // --- Writing --------------------------------------------------------------

  static List<String> _parts(String path) => [
    for (final part in path.split('/'))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  static Json _splitName(String name, String path) {
    final parts = [..._parts(path), ..._parts(name)];
    return {
      'path': parts.take(parts.length - 1).join(' / '),
      'name': parts.isEmpty ? name : parts.last,
    };
  }

  static String _nameOf(AssetKind kind) => switch (kind) {
    AssetKind.components => tr('Component'),
    AssetKind.colors => tr('Color'),
    AssetKind.typographies => tr('Text style'),
  };

  static Json _stamped(Json json) => {
    ...json,
    'modifiedAt': DateTime.now().toUtc().toIso8601String(),
  };

  /// Writes entries and passes on their values, in one step. `null` deletes.
  void _write(String label, Map<(AssetKind, String), Json?> items) {
    final fileId = _fileId;
    _editor.replaceDocument(label, (document) {
      final entries = {...document.entries};
      for (final MapEntry(key: (kind, id), :value) in items.entries) {
        final path = 'files/$fileId/${kind.folder}/$id.json';
        value == null
            ? entries.remove(path)
            : entries[path] = Uint8List.fromList(
                utf8.encode(jsonEncode(value)),
              );
      }
      PenpotDocument next = document.copyWith(entries: entries);
      for (final MapEntry(key: (kind, id), :value) in items.entries) {
        final item = value == null ? null : LibraryItem(value);
        next = switch (kind) {
          AssetKind.colors => syncColor(next, fileId, id, item),
          AssetKind.typographies => syncTypography(next, fileId, id, item),
          AssetKind.components => next,
        };
      }
      return next;
    });
  }
}
