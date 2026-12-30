import 'dart:collection';
import 'dart:ui';

import 'shape.dart';

/// Traits by which the shapes of a page often have to be found.
enum ShapeTrait {
  /// Top shape of a component, main component as well as copy.
  componentRoot,
  mainComponent,

  /// Refers to another shape as part of a copy.
  reference,

  /// Board with guides of its own.
  boardGrids,

  /// Shows what lies behind it blurred.
  blursBackdrop,
  interactions;

  bool fits(Shape shape) => switch (this) {
    componentRoot => shape.isComponentRoot,
    mainComponent => shape.isMainComponent,
    reference => shape.form.json['shapeRef'] is String,
    boardGrids =>
      shape.type == ShapeType.frame &&
          shape.form.json['grids'] is List<Object?>,
    blursBackdrop => shape.type != ShapeType.svgRaw && shape.backgroundBlur > 0,
    interactions => switch (shape.form.json['interactions']) {
      final List<Object?> links => links.isNotEmpty,
      _ => false,
    },
  };
}

/// Shapes of a page by their ID, immutable.
///
/// A new state does not copy everything, it only remembers what differs from a
/// common base. This way a step costs hardly anything even on pages with tens
/// of thousands of shapes, and what has changed between two states is known
/// without comparing everything.
class ShapeMap extends UnmodifiableMapBase<String, Shape> {
  factory ShapeMap(Map<String, Shape> shapes) =>
      shapes is ShapeMap ? shapes : ShapeMap._(_Stock(shapes), const {});

  ShapeMap._(this._stock, this._over, [this._glide]);

  final _Stock _stock;

  /// New and changed ones, `null` stands for those removed from the base.
  final Map<String, Shape?> _over;

  final _Glide? _glide;

  Map<String, Shape> get _base => _stock.shapes;

  /// The next state. What is in both [changed] and [removed] is gone.
  ShapeMap replaced(Map<String, Shape> changed, Set<String> removed) {
    if (_glide != null) return _settled.replaced(changed, removed);
    final over = <String, Shape?>{..._over, ...changed};
    for (final id in removed) {
      if (_base.containsKey(id)) {
        over[id] = null;
      } else {
        over.remove(id);
      }
    }
    final next = ShapeMap._(_stock, over);
    // If too much differs, a new base is worthwhile.
    if (over.length <= 64 || over.length * 6 <= _base.length) return next;
    final stock = _Stock({
      for (final entry in next.entries) entry.key: entry.value,
    });
    final onlyMoved = over.entries.every((entry) {
      final (now, old) = (entry.value, _base[entry.key]);
      return now != null && old != null && now.movedSince(old) != null;
    });
    if (onlyMoved) stock._found.addAll(_stock._found);
    return ShapeMap._(stock, const {});
  }

  /// The same with the shapes [ids] moved by [way]. Each of them is only moved
  /// when somebody asks for it.
  ShapeMap glided(Set<String> ids, Offset way) {
    // The same ones once more simply go further.
    if (_glide case final glide? when identical(glide.ids, ids)) {
      return ShapeMap._(_stock, _over, _Glide(ids, glide.way + way));
    }
    return ShapeMap._(_settled._stock, _settled._over, _Glide(ids, way));
  }

  late final ShapeMap _settled = switch (_glide) {
    null => this,
    final glide => ShapeMap._(
      _stock,
      _over,
    ).replaced({for (final id in glide.ids) id: ?this[id]}, const {}),
  };

  /// The last comparisons, because every step asks for the same ones several
  /// times. Of a closed file, only the changed shapes stay alive that way.
  static final List<
    ({
      WeakReference<ShapeMap> now,
      WeakReference<ShapeMap> before,
      List<Shape> changes,
    })
  >
  _compared = [];

  /// Shapes that did not exist in [before] or were different there.
  List<Shape> changedSince(ShapeMap before) {
    if (identical(this, before)) return const [];
    for (final known in _compared) {
      if (identical(known.now.target, this) &&
          identical(known.before.target, before)) {
        return known.changes;
      }
    }
    final changes = _changedSince(before);
    if (_compared.length > 3) _compared.removeAt(0);
    _compared.add((
      now: WeakReference(this),
      before: WeakReference(before),
      changes: changes,
    ));
    return changes;
  }

  List<Shape> _changedSince(ShapeMap before) => identical(_stock, before._stock)
      ? [
          // What only differs in [before] applies here as in the base.
          for (final id in {
            ..._over.keys,
            ...before._over.keys,
            ...?_glide?.ids,
            ...?before._glide?.ids,
          })
            if (this[id] case final shape? when !identical(before[id], shape))
              shape,
        ]
      : [
          for (final MapEntry(key: id, value: shape) in entries)
            if (!identical(before[id], shape)) shape,
        ];

  /// Everything with the trait [trait].
  Iterable<Shape> having(ShapeTrait trait) {
    final known = _stock.having(trait);
    if (_over.isEmpty) return known.map((id) => this[id]!);
    return [
      for (final id in known)
        if (this[id] case final shape? when trait.fits(shape)) shape,
      for (final MapEntry(key: id, value: shape) in _over.entries)
        if (shape != null && trait.fits(shape) && !_stock.has(trait, id))
          this[id]!,
    ];
  }

  // --- Map ----------------------------------------------------------------

  @override
  Shape? operator [](Object? key) {
    final shape = _lying(key);
    return shape == null ? null : _glide?.of(shape) ?? shape;
  }

  /// Without what [_glide] moves.
  Shape? _lying(Object? key) {
    if (_over.isEmpty) return _base[key];
    final over = _over[key];
    if (over != null) return over;
    return _over.containsKey(key) ? null : _base[key];
  }

  @override
  bool containsKey(Object? key) => _lying(key) != null;

  @override
  late final int length = _over.entries.fold(
    _base.length,
    (sum, entry) =>
        sum +
        (entry.value == null
            ? -1
            : _base.containsKey(entry.key)
            ? 0
            : 1),
  );

  @override
  bool get isEmpty => length == 0;

  @override
  bool get isNotEmpty => length > 0;

  @override
  Iterable<MapEntry<String, Shape>> get entries => switch (_glide) {
    null => _lyingEntries,
    final glide => _lyingEntries.map(
      (entry) => switch (glide.of(entry.value)) {
        final moved? => MapEntry(entry.key, moved),
        null => entry,
      },
    ),
  };

  /// New ones come after the base, in the order in which they were added.
  Iterable<MapEntry<String, Shape>> get _lyingEntries => _over.isEmpty
      ? _base.entries
      : _base.entries
            .map(
              (entry) => switch (_over[entry.key]) {
                final over? => MapEntry(entry.key, over),
                null => _over.containsKey(entry.key) ? null : entry,
              },
            )
            .nonNulls
            .followedBy([
              for (final MapEntry(:key, :value) in _over.entries)
                if (value != null && !_base.containsKey(key))
                  MapEntry(key, value),
            ]);

  @override
  Iterable<String> get keys =>
      _over.isEmpty ? _base.keys : _lyingEntries.map((entry) => entry.key);

  @override
  Iterable<Shape> get values => _over.isEmpty && _glide == null
      ? _base.values
      : entries.map((entry) => entry.value);
}

/// Shapes that all lie [way] further than the map says.
class _Glide {
  _Glide(this.ids, this.way);

  final Set<String> ids;
  final Offset way;

  /// Those that somebody has asked for.
  final Map<String, Shape> _moved = {};

  /// [shape] in its place, `null` if it stays where it is.
  Shape? of(Shape shape) => ids.contains(shape.id)
      ? _moved[shape.id] ??= shape.translated(way.dx, way.dy)
      : null;
}

/// Base of several states. What was searched for in it stays found.
class _Stock {
  _Stock(this.shapes);

  final Map<String, Shape> shapes;
  final Map<ShapeTrait, Set<String>> _found = {};

  Set<String> having(ShapeTrait trait) => _found[trait] ??= {
    for (final MapEntry(:key, :value) in shapes.entries)
      if (trait.fits(value)) key,
  };

  bool has(ShapeTrait trait, String id) => having(trait).contains(id);
}
