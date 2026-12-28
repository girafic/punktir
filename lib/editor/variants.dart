import 'dart:math' as math;
import 'dart:ui';

import '../format/document_edit.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'components.dart';
import 'duplicate.dart';
import 'layout_attrs.dart';
import 'layout_edit.dart';
import 'paint_edit.dart';
import 'shape_factory.dart';
import 'structure.dart';

/// Variants: components that differ in named properties.
///
/// Together they are in a board, the set. It carries `isVariantContainer`,
/// every main component in it `variantId` and `variantName`, and the properties
/// are in the entry of the component under `variantProperties`. Set, main
/// components and entries always have the same name, otherwise Penpot considers
/// the file broken. [settleVariants] takes care of that after every change.

typedef VariantProperty = ({String name, String value});

/// Longest name that Penpot accepts.
const int _maxLength = 60;

const String _propertyPrefix = 'Property ';
const String _valuePrefix = 'Value ';

/// A variant in its set.
typedef Variant = ({Shape main, List<VariantProperty> properties});

class VariantSet {
  VariantSet._(this.page, this.container, this.variants);

  /// Set with the board [id] on [page]. `null` if it is none.
  static VariantSet? of(PenpotDocument document, PenpotPage page, String id) {
    final container = page[id];
    if (container == null || !container.isVariantContainer) return null;
    return VariantSet._(page, container, [
      // The first variant is at the top of the layer list.
      for (final child in container.children.reversed)
        if (page[child] case final main? when main.isMainComponent)
          if (componentEntry(document, page.fileId, main) case final entry?)
            if (main.json['variantId'] == id)
              (main: main, properties: _propertiesOf(entry)),
    ]);
  }

  /// Set that [shape] is, or in which it is a variant.
  static VariantSet? around(
    PenpotDocument document,
    PenpotPage page,
    Shape shape,
  ) => shape.isVariantContainer
      ? of(document, page, shape.id)
      : shape.isMainComponent && shape.json['variantId'] != null
      ? of(document, page, shape.parentId)
      : null;

  final PenpotPage page;
  final Shape container;
  final List<Variant> variants;

  /// Names of the properties, the same for all variants.
  late final List<String> names = [
    for (final property
        in variants.lastOrNull?.properties ?? const <VariantProperty>[])
      property.name,
  ];

  Variant? operator [](String mainId) =>
      variants.where((v) => v.main.id == mainId).firstOrNull;

  Variant? ofComponent(Object? componentId) => variants
      .where((v) => v.main.json['componentId'] == componentId)
      .firstOrNull;

  /// Values that occur at position [index].
  List<String> valuesOf(int index) => {
    for (final variant in variants)
      if (index < variant.properties.length) variant.properties[index].value,
  }.toList();

  /// Variants that equal another one in everything. Only one of them can be
  /// chosen on a copy.
  List<Variant> get duplicates {
    String key(Variant variant) =>
        variant.properties.map((p) => '${p.name}=${p.value}').join('\n');
    final counts = <String, int>{};
    for (final variant in variants) {
      counts.update(key(variant), (n) => n + 1, ifAbsent: () => 1);
    }
    return [
      for (final variant in variants)
        if (counts[key(variant)]! > 1) variant,
    ];
  }

  /// Variants whose name did not match the pattern in Penpot.
  List<Variant> get malformed => [
    for (final variant in variants)
      if (variant.main.json['variantError'] != null) variant,
  ];

  /// Variant that comes closest to a copy of [componentId] if the property
  /// [index] gets the value [value]. Earlier ones count more, like
  /// `properties-distance` in Penpot.
  Variant? nearest(Object? componentId, int index, String value) {
    final now = ofComponent(componentId);
    if (now == null || index >= now.properties.length) return null;
    final wanted = [
      for (final (i, p) in now.properties.indexed) i == index ? value : p.value,
    ];
    int distance(Variant variant) {
      var sum = 0;
      for (final (i, p) in variant.properties.indexed) {
        if (i < wanted.length && p.value != wanted[i]) {
          sum += 1 << math.min(wanted.length - i, 30);
        }
      }
      return sum;
    }

    Variant? best;
    for (final variant in variants) {
      if (variant.main.id == now.main.id ||
          index >= variant.properties.length ||
          variant.properties[index].value != value) {
        continue;
      }
      if (best == null || distance(variant) < distance(best)) best = variant;
    }
    return best;
  }
}

/// Library entry of the main component [main].
Json? componentEntry(PenpotDocument document, String fileId, Shape main) {
  final bytes =
      document.entries[componentPath(fileId, '${main.json['componentId']}')];
  return bytes == null ? null : asJson(decodeJson(bytes));
}

List<VariantProperty> _propertiesOf(Json entry) => [
  for (final property in asJsonList(entry['variantProperties']))
    (
      name: property['name'] as String? ?? '',
      value: property['value'] as String? ?? '',
    ),
];

/// Values without the empty ones, this is how they are on the shape as
/// `variantName`.
String variantLabel(Iterable<VariantProperty> properties) => [
  for (final p in properties)
    if (p.value.isNotEmpty) p.value,
].join(', ');

/// Comma and equals sign separate properties and values in Penpot.
String _clean(String text) {
  final plain = text.replaceAll(RegExp('[,=]'), '').trim();
  return plain.length <= _maxLength
      ? plain
      : plain.substring(0, _maxLength).trim();
}

/// [text] with a number behind it, shortened to the allowed length.
String _numbered(String text, int number) {
  final suffix = '($number)';
  final room = _maxLength - suffix.length - 1;
  final head = text.length <= room ? text : text.substring(0, room).trim();
  return head.isEmpty ? suffix : '$head $suffix';
}

String _unique(String name, Iterable<String> taken) {
  if (!taken.contains(name)) return name;
  final base = name.replaceFirst(RegExp(r'\s*\(\d+\)$'), '');
  for (var i = 1; ; i++) {
    final next = _numbered(base, i);
    if (!taken.contains(next)) return next;
  }
}

String _nextName(Iterable<String> names) {
  final numbers = [
    for (final name in names)
      if (name.startsWith(_propertyPrefix))
        ?int.tryParse(name.substring(_propertyPrefix.length)),
  ];
  return '$_propertyPrefix'
      '${[names.length, ...numbers].reduce(math.max) + 1}';
}

/// First value `Value n` that does not exist yet, starting at [from].
String _nextValue(Iterable<String> taken, [int from = 1]) {
  for (var i = from; ; i++) {
    if (!taken.contains('$_valuePrefix$i')) return '$_valuePrefix$i';
  }
}

// --- Properties --------------------------------------------------------------

/// Writes [properties] per main component into entries and shapes.
PenpotDocument _written(
  PenpotDocument document,
  PenpotPage page,
  Map<String, List<VariantProperty>> properties, {
  String? containerId,
  String? name,
}) {
  final entries = {...document.entries};
  final changed = <String, Shape>{};
  for (final MapEntry(key: id, value: list) in properties.entries) {
    final main = page[id]!;
    final entry = componentEntry(document, page.fileId, main);
    if (entry == null) continue;
    final label = splitComponentName(name ?? main.name);
    final next = {
      ...entry,
      if (name != null) ...{'name': label.name, 'path': label.path},
      'variantId': containerId ?? main.json['variantId'],
      'variantProperties': [
        for (final p in list) {'name': p.name, 'value': p.value},
      ],
    };
    if (!sameJson(entry, next)) {
      entries[componentPath(page.fileId, '${main.json['componentId']}')] =
          encodeComponent(next);
    }
    final patch = {
      'name': ?name,
      'variantId': ?containerId,
      'variantName': variantLabel(list),
    };
    if (main.json['variantError'] != null ||
        patch.entries.any((e) => main.json[e.key] != e.value)) {
      changed[id] = main.patched(patch, remove: const ['variantError']);
    }
  }
  return withFeature(
    document.copyWith(entries: entries).withPage(page.withShapes(changed)),
    page.fileId,
    'variants/v1',
  );
}

PenpotDocument _update(
  PenpotDocument document,
  VariantSet set,
  List<VariantProperty> Function(Variant variant, int number) update,
) => _written(document, set.page, {
  for (final (i, variant) in set.variants.indexed)
    variant.main.id: update(variant, i),
});

/// New property for all variants. With [fill], each gets a value of its own,
/// otherwise it stays empty.
PenpotDocument addVariantProperty(
  PenpotDocument document,
  VariantSet set, {
  String? name,
  bool fill = false,
}) {
  final wanted = _clean(name ?? '');
  final unique = _unique(
    wanted.isEmpty ? _nextName(set.names) : wanted,
    set.names,
  );
  return _update(
    document,
    set,
    (variant, i) => [
      ...variant.properties,
      (name: unique, value: fill ? '$_valuePrefix${i + 1}' : ''),
    ],
  );
}

PenpotDocument renameVariantProperty(
  PenpotDocument document,
  VariantSet set,
  int index,
  String name,
) {
  final clean = _clean(name);
  if (clean.isEmpty || clean == set.names[index]) return document;
  final unique = _unique(clean, [
    for (final (i, other) in set.names.indexed)
      if (i != index) other,
  ]);
  return _update(
    document,
    set,
    (variant, _) => [
      for (final (i, p) in variant.properties.indexed)
        i == index ? (name: unique, value: p.value) : p,
    ],
  );
}

/// Removes a property, the last one stays. Variants that would be equal
/// afterwards get a number.
PenpotDocument removeVariantProperty(
  PenpotDocument document,
  VariantSet set,
  int index,
) {
  if (set.names.length < 2) return document;
  final seen = <String>{};
  return _update(document, set, (variant, _) {
    var left = [
      for (final (i, p) in variant.properties.indexed)
        if (i != index) p,
    ];
    String key() => left.map((p) => p.value).join('\n');
    if (!seen.add(key())) {
      final filled = left.lastIndexWhere((p) => p.value.isNotEmpty);
      final at = math.max(0, filled);
      final base = left[at];
      for (var n = 1; !seen.add(key()); n++) {
        left = [...left]
          ..[at] = (name: base.name, value: _numbered(base.value, n));
      }
    }
    return left;
  });
}

PenpotDocument moveVariantProperty(
  PenpotDocument document,
  VariantSet set,
  int from,
  int to,
) => _update(document, set, (variant, _) {
  final list = [...variant.properties];
  if (from >= list.length || to >= list.length) return list;
  list.insert(to, list.removeAt(from));
  return list;
});

/// Sets the value of a property on the variant [mainId].
PenpotDocument setVariantValue(
  PenpotDocument document,
  VariantSet set,
  String mainId,
  int index,
  String value,
) => _written(document, set.page, {
  mainId: [
    for (final (i, p) in set[mainId]!.properties.indexed)
      i == index ? (name: p.name, value: _clean(value)) : p,
  ],
});

/// Properties as text, `Size=Large, Color=Red`. This is how Penpot renames a
/// variant in the layers. Empty ones are left out.
String variantFormula(Iterable<VariantProperty> properties) => [
  for (final p in properties)
    if (p.value.trim().isNotEmpty) '${p.name}=${p.value}',
].join(', ');

/// Reverse of [variantFormula], `null` for a text that does not look like that.
List<VariantProperty>? parseVariantFormula(String text) {
  final result = <VariantProperty>[];
  for (final part in text.split(',')) {
    final at = part.indexOf('=');
    if (at < 0) return null;
    final name = part.substring(0, at);
    final value = part.substring(at + 1);
    if (name.trim().isEmpty ||
        name.length > _maxLength ||
        value.length > _maxLength) {
      return null;
    }
    if (value.trim().isEmpty) continue;
    result.add((
      name: _unique(name.trim(), [for (final p in result) p.name]),
      value: _clean(value),
    ));
  }
  return result;
}

/// Sets all properties of the variant [mainId] from a formula, see
/// [variantFormula]. The whole set gets new ones, and what is empty everywhere
/// afterwards goes. If the text does not fit, it stays as an error, as in
/// Penpot.
PenpotDocument setVariantFormula(
  PenpotDocument document,
  VariantSet set,
  String mainId,
  String text,
) {
  final wanted = parseVariantFormula(text);
  final values = {
    for (final p in wanted ?? const <VariantProperty>[]) p.name: p.value,
  };
  final names = {...set.names, ...values.keys}.toList();
  final rows = {
    for (final variant in set.variants)
      variant.main.id: [
        for (final (i, name) in names.indexed)
          variant.main.id == mainId
              ? values[name] ?? ''
              : i < variant.properties.length
              ? variant.properties[i].value
              : '',
      ],
  };
  final used = [
    for (var i = 0; i < names.length; i++)
      if (rows.values.any((row) => row[i].isNotEmpty)) i,
  ];
  final next = _written(document, set.page, {
    for (final MapEntry(key: id, value: row) in rows.entries)
      id: [
        for (final i in used.isEmpty ? const [0] : used)
          (name: names[i], value: row[i]),
      ],
  });
  if (wanted != null) return next;
  final page = next.latest(set.page);
  return next.withPage(
    page.withShapes({
      mainId: page[mainId]!.patched({'variantError': text}),
    }),
  );
}

// --- Creating ----------------------------------------------------------------

/// Padding around the variants and distance between them.
const double _margin = 30;
const double _gap = 20;

/// Appearance of a set, as in Penpot.
Shape _styled(Shape board, String name) => board.patched({
  'name': name,
  'isVariantContainer': true,
  'fills': <Json>[],
  'strokes': [
    {...PaintKind.stroke.initial(), 'strokeColor': '#bb97d8', 'strokeWidth': 2},
  ],
  for (final corner in const ['r1', 'r2', 'r3', 'r4']) corner: 20,
});

List<String> _path(String name) => [
  for (final part in name.split('/'))
    if (part.trim().isNotEmpty) part.trim(),
];

/// Turns the component [mainId] into a set with two variants. Folders in the
/// name become values, so `Button / Red` becomes `Button` with the value `Red`.
/// `added` is the new variant.
({PenpotDocument document, String added}) createVariants(
  PenpotDocument document,
  PenpotPage page,
  String mainId,
) {
  final main = page[mainId]!;
  final path = _path(main.name);
  final name = path.firstOrNull ?? main.name;
  final setId = newId();
  final wrapped = wrapInBoard(page, {mainId}, boardId: setId, name: name);
  final board = wrapped[setId]!;
  final framed = wrapped.withShapes({
    setId: patchLayout(
      _styled(board, name).withLocalRect(board.selrect.inflate(_margin)),
      const {
        'layout': 'flex',
        'layoutFlexDir': 'row',
        'layoutGapType': 'multiple',
        'layoutGap': {'rowGap': 0, 'columnGap': _gap},
        'layoutAlignItems': 'start',
        'layoutJustifyContent': 'start',
        'layoutAlignContent': 'stretch',
        'layoutWrapType': 'nowrap',
        'layoutPaddingType': 'simple',
        'layoutPadding': {
          'p1': _margin,
          'p2': _margin,
          'p3': _margin,
          'p4': _margin,
        },
        'layoutItemHSizing': 'auto',
        'layoutItemVSizing': 'auto',
      },
    ),
    mainId: _inSet(wrapped[mainId]!, flow: true),
  });
  final values = path.skip(1).toList();
  final written = _written(
    document,
    framed,
    {
      mainId: [
        for (final (i, value) in (values.isEmpty ? [''] : values).indexed)
          (
            name: '$_propertyPrefix${i + 1}',
            value: value.isEmpty ? '${_valuePrefix}1' : _clean(value),
          ),
      ],
    },
    containerId: setId,
    name: name,
  );
  final next = written.latest(page);
  return addVariant(written, next, mainId);
}

/// Main component without remains of its old home. It does not fill any space
/// in the flow of the set, because the set follows it.
Shape _inSet(Shape main, {required bool flow}) {
  final next = withoutItemData(main);
  return flow
      ? next.patched(const {}, remove: const ['constraintsH', 'constraintsV'])
      : next.patched(const {'constraintsH': 'left', 'constraintsV': 'top'});
}

/// Combines the components [ids] into a set. What their names have in common
/// becomes its name, the rest becomes values.
///
/// A list determines the order, otherwise the one in the layers counts.
({PenpotDocument document, String setId}) combineAsVariants(
  PenpotDocument document,
  PenpotPage page,
  Iterable<String> chosen,
) {
  final ids = chosen.toSet();
  final mains = chosen is List<String>
      ? [for (final id in ids) page[id]!]
      : inPaintOrder(page, ids).reversed.toList();
  final paths = [for (final main in mains) _path(main.name)];
  var shared = 0;
  while (paths.every((p) => p.length > shared) &&
      paths.every((p) => p[shared] == paths.first[shared])) {
    shared++;
  }
  final name = shared == 0 ? 'Component' : paths.first.take(shared).join(' / ');
  final count = math.max(
    1,
    paths.map((p) => p.length - shared).reduce(math.max),
  );

  final setId = newId();
  final wrapped = wrapInBoard(page, ids, boardId: setId, name: name);
  final board = wrapped[setId]!;
  final framed = wrapped.withShapes({
    setId: _styled(board, name)
        .withLocalRect(board.selrect.inflate(_margin))
        // The first variant is at the top of the layer list.
        .patched({
          'shapes': [for (final main in mains.reversed) main.id],
        }),
    for (final id in ids) id: _inSet(wrapped[id]!, flow: false),
  });
  final used = {for (final p in paths) ...p.skip(shared)};
  return (
    document: _written(
      document,
      framed,
      {
        for (final (i, main) in mains.indexed)
          main.id: [
            for (var at = 0; at < count; at++)
              (
                name: '$_propertyPrefix${at + 1}',
                value: shared + at < paths[i].length
                    ? _clean(paths[i][shared + at])
                    : at == count - 1 && paths[i].length == shared
                    ? _taken(used, _nextValue(used))
                    : '',
              ),
          ],
      },
      containerId: setId,
      name: name,
    ),
    setId: setId,
  );
}

String _taken(Set<String> used, String value) {
  used.add(value);
  return value;
}

/// Creates another variant next to [mainId], at first the same except for the
/// last value. Corresponds to `add-new-variant` in Penpot.
({PenpotDocument document, String added}) addVariant(
  PenpotDocument document,
  PenpotPage page,
  String mainId,
) {
  final main = page[mainId]!;
  final set = VariantSet.of(document, page, main.parentId)!;
  final board = set.container;
  final copy = cloneShapes(
    page,
    source: page,
    originals: [main],
    delta: board.hasLayout
        ? Offset.zero
        // To the right of everything, the board grows along.
        : Offset(board.selrect.right + _gap - _margin - main.selrect.left, 0),
    into: board,
    index: 0,
    asMains: true,
  );
  final added = copy.ids.single;
  var next = copy.page;
  if (!board.hasLayout) {
    final rect = board.selrect;
    next = next.withShapes({
      board.id: next[board.id]!.withLocalRect(
        rect.topLeft &
            Size(rect.width + main.selrect.width + _gap, rect.height),
      ),
      added: _inSet(next[added]!, flow: false),
    });
  }
  final properties = set[mainId]!.properties;
  final last = properties.length - 1;
  final cloned = withClonedComponents(document.withPage(next), copy.components);
  return (
    document: _written(cloned, cloned.latest(page), {
      added: [
        for (final (i, p) in properties.indexed)
          i == last
              ? (
                  name: p.name,
                  value: _nextValue(
                    set.valuesOf(last),
                    set.valuesOf(last).length + 1,
                  ),
                )
              : p,
      ],
    }),
    added: added,
  );
}

// --- Catching up -------------------------------------------------------------

/// Puts variants in order after a change: what slipped into a set becomes a
/// variant, what left it a component of its own, and a renamed set passes its
/// name on. Corresponds to what `generate-relocate` does on the side in Penpot.
PenpotDocument settleVariants(PenpotDocument before, PenpotDocument after) {
  if (identical(before, after)) return after;
  final old = {for (final page in before.pages) page.id: page};
  var next = after;
  for (final page in after.pages) {
    final previous = old[page.id];
    if (identical(previous, page)) continue;
    final leaving = <Shape>[];
    final joining = <String, List<String>>{};
    final renamed = <String>{};
    for (final shape
        in previous == null
            ? page.objects.values
            : page.changedSince(previous)) {
      if (shape.isVariantContainer) {
        if (previous?[shape.id]?.name != shape.name) renamed.add(shape.id);
      } else if (shape.isMainComponent) {
        final parent = page[shape.parentId];
        final variantId = shape.json['variantId'];
        if (parent != null && parent.isVariantContainer) {
          if (variantId != parent.id) {
            joining.putIfAbsent(parent.id, () => []).add(shape.id);
          } else if (shape.name != parent.name) {
            renamed.add(parent.id);
          }
        } else if (variantId != null) {
          leaving.add(shape);
        }
      }
    }
    if (leaving.isNotEmpty) next = _left(next, page, leaving);
    for (final MapEntry(key: setId, value: ids) in joining.entries) {
      next = _joined(next, next.latest(page), setId, ids);
    }
    for (final setId in renamed) {
      next = _renamed(next, next.latest(page), setId);
    }
  }
  return next;
}

/// Variants become components of their own, `Button` with `Red, Large` is
/// called `Button / Red / Large` afterwards.
PenpotDocument _left(
  PenpotDocument document,
  PenpotPage page,
  List<Shape> mains,
) {
  final entries = {...document.entries};
  final changed = <String, Shape>{};
  for (final main in mains) {
    final label = main.json['variantName'] as String? ?? '';
    final name = joinComponentName(
      splitComponentName(
        [main.name, ...label.split(', ').where((v) => v.isNotEmpty)].join('/'),
      ),
    );
    changed[main.id] = main.patched(
      {'name': name},
      remove: const ['variantId', 'variantName'],
    );
    final entry = componentEntry(document, page.fileId, main);
    if (entry == null) continue;
    final split = splitComponentName(name);
    entries[componentPath(
      page.fileId,
      '${main.json['componentId']}',
    )] = encodeComponent(
      {...entry, 'name': split.name, 'path': split.path}
        ..remove('variantId')
        ..remove('variantProperties'),
    );
  }
  return document
      .copyWith(entries: entries)
      .withPage(document.latest(page).withShapes(changed));
}

/// Takes the main components [ids] into the set [setId] they already lie in.
/// Corresponds to `generate-make-shapes-variant`.
PenpotDocument _joined(
  PenpotDocument document,
  PenpotPage page,
  String setId,
  List<String> ids,
) {
  final set = VariantSet.of(document, page, setId)!;
  final name = set.container.name;
  var names = [...set.names];
  final values = <String, List<String>>{};
  for (final id in ids) {
    final main = page[id]!;
    final own = _propertiesOf(
      componentEntry(document, page.fileId, main) ?? const {},
    );
    final list = List.filled(names.length, '', growable: true);
    if (own.isNotEmpty) {
      // From another set: equal names keep their place, the rest fills up.
      final free = [
        for (var i = 0; i < names.length; i++)
          if (!own.any((p) => p.name == names[i])) i,
      ];
      for (final property in own) {
        if (property.value.isEmpty) continue;
        final at = names.indexOf(property.name);
        if (at >= 0 && at < list.length) {
          list[at] = property.value;
        } else if (free.isNotEmpty) {
          list[free.removeAt(0)] = property.value;
        } else {
          list.add(property.value);
        }
      }
    } else {
      final own = main.name.startsWith('$name / ')
          ? main.name.substring(name.length + 3)
          : main.name.startsWith(name)
          ? main.name.substring(name.length)
          : main.name;
      for (final (i, part) in _path(own).indexed) {
        if (i < list.length) {
          list[i] = _clean(part);
        } else {
          list.add(_clean(part));
        }
      }
    }
    values[id] = list;
  }
  // An empty set has no properties yet.
  final count = [
    1,
    names.length,
    for (final list in values.values) list.length,
  ].reduce(math.max);
  while (names.length < count) {
    names = [...names, _nextName(names)];
  }
  final used = {
    for (final variant in set.variants)
      for (final p in variant.properties) p.value,
  };
  return _written(
    document,
    page,
    {
      for (final variant in set.variants)
        variant.main.id: [
          for (final (i, n) in names.indexed)
            (
              name: n,
              value: i < variant.properties.length
                  ? variant.properties[i].value
                  : '',
            ),
        ],
      for (final MapEntry(key: id, value: list) in values.entries)
        id: [
          for (final (i, n) in names.indexed)
            (
              name: n,
              value: i < list.length && list[i].isNotEmpty
                  ? list[i]
                  : i == names.length - 1 && list.every((v) => v.isEmpty)
                  ? _taken(used, _nextValue(used))
                  : '',
            ),
        ],
    },
    containerId: setId,
    name: name,
  );
}

/// Passes the name of the set on to its variants.
PenpotDocument _renamed(
  PenpotDocument document,
  PenpotPage page,
  String setId,
) {
  final container = page[setId]!;
  final name = joinComponentName(splitComponentName(container.name));
  final named = name == container.name
      ? page
      : page.withShapes({
          setId: container.patched({'name': name}),
        });
  final set = VariantSet.of(document, named, setId)!;
  return _written(
    document,
    named,
    {for (final variant in set.variants) variant.main.id: variant.properties},
    containerId: setId,
    name: name,
  );
}
