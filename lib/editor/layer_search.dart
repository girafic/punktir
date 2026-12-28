import 'package:flutter/foundation.dart';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'editor_controller.dart';
import 'structure.dart';
import 'text_edit.dart';

enum SearchScope {
  texts('Text content'),
  names('Layer names');

  const SearchScope(this._label);

  final String _label;
  String get label => tr(_label);
}

/// Kinds of layers that the search can be limited to, in the order of the menu
/// in Penpot.
enum LayerKind {
  boards('Boards', 'board'),
  groups('Groups', 'group'),
  masks('Masks', 'mask'),
  components('Components', 'component'),
  texts('Texts', 'text'),
  images('Images', 'img'),
  shapes('Shapes', 'path');

  const LayerKind(this._label, this.icon);

  final String _label;
  String get label => tr(_label);
  final String icon;

  /// Like `match-filters?` in Penpot's `layers.cljs`. A component is a board
  /// as well.
  bool covers(Shape shape) => switch (this) {
    boards => shape.type == ShapeType.frame,
    groups =>
      shape.type == ShapeType.group &&
          !shape.isMaskedGroup &&
          !shape.isComponentRoot,
    masks => shape.isMaskedGroup,
    components => shape.isComponentRoot,
    texts => shape.type == ShapeType.text,
    images =>
      shape.type == ShapeType.image ||
          shape.fills.any((fill) => fill.image != null) ||
          shape.strokes.any((stroke) => stroke.source.image != null),
    shapes => const {
      ShapeType.rect,
      ShapeType.circle,
      ShapeType.path,
      ShapeType.boolean,
    }.contains(shape.type),
  };
}

/// Searches the layers of the open page, with replacing if wanted. As in
/// Penpot, upper and lower case do not matter.
class LayerSearch extends ChangeNotifier {
  LayerSearch(this._editor, {required this.onReveal});

  final EditorController _editor;

  /// A hit is selected and should be visible on the canvas.
  final VoidCallback onReveal;

  bool _isOpen = false;
  bool _replaces = false;
  SearchScope _scope = SearchScope.names;
  String _query = '';
  String _replacement = '';

  /// Counts up every time it opens, the search field then gets the focus again.
  int openings = 0;

  bool get isOpen => _isOpen;

  /// Also shows the field for replacing.
  bool get replaces => _replaces;

  SearchScope get scope => _scope;
  set scope(SearchScope value) {
    _scope = value;
    notifyListeners();
  }

  Set<LayerKind> _kinds = const {};

  /// Only layers of these kinds are hits. Empty means all.
  Set<LayerKind> get kinds => _kinds;

  void addKind(LayerKind kind) {
    _kinds = {..._kinds, kind};
    notifyListeners();
  }

  void removeKind(LayerKind kind) {
    _kinds = {..._kinds}..remove(kind);
    notifyListeners();
  }

  String get query => _query;
  set query(String value) {
    _query = value;
    notifyListeners();
  }

  String get replacement => _replacement;
  set replacement(String value) {
    _replacement = value;
    notifyListeners();
  }

  bool get isActive => _isOpen && (_query.isNotEmpty || _kinds.isNotEmpty);

  /// Without a text there is nothing to replace, only something to filter.
  bool get canReplace => _query.isNotEmpty && results.isNotEmpty;

  /// Opens the search. If it is already open in exactly this way, it closes.
  void toggle({required bool replaces}) {
    final scope = replaces ? SearchScope.texts : SearchScope.names;
    if (_isOpen && _replaces == replaces && _scope == scope) return close();
    _isOpen = true;
    _replaces = replaces;
    _scope = scope;
    openings++;
    notifyListeners();
  }

  /// Shows or hides replacing and leaves everything else as it is.
  void toggleReplace() {
    _replaces = !_replaces;
    notifyListeners();
  }

  void close() {
    if (!_isOpen) return;
    _isOpen = false;
    _query = '';
    _replacement = '';
    _kinds = const {};
    notifyListeners();
  }

  // --- Hits -----------------------------------------------------------------

  Object? _key;
  List<Shape> _results = const [];

  /// Hits in the order of the layer list.
  List<Shape> get results {
    final page = _editor.shownPage;
    if (!isActive || page == null) return const [];
    final key = (page, _query, _scope, _replaces, _kinds);
    if (key == _key) return _results;
    _key = key;
    return _results = _find(page);
  }

  RegExp get _pattern =>
      RegExp(RegExp.escape(_query), caseSensitive: false, unicode: true);

  List<Shape> _find(PenpotPage page) {
    final pattern = _pattern;
    bool matches(Shape shape) => switch (_scope) {
      SearchScope.texts =>
        shape.type == ShapeType.text &&
            plainContent(asJson(shape.json['content'])).contains(pattern),
      // Variants are named after their set and differ in their values. Those
      // are in the properties, there is nothing to replace there.
      SearchScope.names when isVariant(shape) =>
        !(_replaces && _query.isNotEmpty) &&
            '${shape.json['variantName'] ?? ''}'.contains(pattern),
      SearchScope.names => shape.name.contains(pattern),
    };
    final found = <Shape>[];
    void visit(Shape parent) {
      for (final id in parent.children.reversed) {
        final shape = page[id];
        if (shape == null) continue;
        if ((_kinds.isEmpty || _kinds.any((kind) => kind.covers(shape))) &&
            matches(shape)) {
          found.add(shape);
        }
        visit(shape);
      }
    }

    visit(page.root);
    return found;
  }

  static bool isVariant(Shape shape) =>
      shape.isMainComponent && shape.json['variantId'] != null;

  /// Position of the selected hit, `null` if none is selected.
  int? get position {
    final selected = _editor.selection.singleOrNull;
    if (selected == null) return null;
    final index = results.indexWhere((shape) => shape.id == selected);
    return index < 0 ? null : index;
  }

  /// Selects the next hit, with [by] -1 the one before.
  void step([int by = 1]) {
    final now = position;
    _show(now == null ? (by > 0 ? 0 : -1) : now + by);
  }

  void _show(int index) {
    final all = results;
    if (all.isEmpty) return;
    _editor.select([all[index % all.length].id]);
    notifyListeners();
    onReveal();
  }

  // --- Replacing ------------------------------------------------------------

  /// Replaces in the selected hit, otherwise in the first one, and goes to the
  /// next.
  void replaceOne() {
    if (!canReplace) return;
    final index = position ?? 0;
    final shape = results.elementAtOrNull(index);
    if (shape == null) return;
    _replaceIn([shape]);
    // The new text can contain the searched one again.
    final stays = results.elementAtOrNull(index)?.id == shape.id;
    if (results.isEmpty) {
      _editor.select([shape.id]);
      notifyListeners();
    } else {
      _show(stays ? index + 1 : index);
    }
  }

  /// Returns how many layers have changed.
  int replaceAll() {
    final shapes = results;
    final before = _editor.page;
    if (!canReplace || before == null) return 0;
    _replaceIn(shapes);
    final after = _editor.page!;
    notifyListeners();
    return shapes
        .where((shape) => !identical(before[shape.id], after[shape.id]))
        .length;
  }

  void _replaceIn(List<Shape> shapes) {
    final pattern = _pattern;
    _editor.batch(tr('Replace'), () {
      // Templates first: their copies catch up and then need not be in the file
      // as an own change.
      for (final copies in const [false, true]) {
        final page = _editor.page!;
        final changed = <String, Shape>{
          for (final shape in shapes)
            if (page[shape.id] case final now? when now.isCopy == copies)
              now.id: ?_replaced(now, pattern),
        };
        if (changed.isEmpty) continue;
        refitGroupsAround(page, changed);
        _editor.apply(tr('Replace'), changed);
      }
    });
  }

  /// `null` if nothing changes.
  Shape? _replaced(Shape shape, RegExp pattern) {
    if (_scope == SearchScope.names) {
      final name = shape.name.replaceAll(pattern, _replacement).trim();
      return name.isEmpty || name == shape.name || isVariant(shape)
          ? null
          : shape.patched({'name': name}, touch: 'name-group');
    }
    final content = asJson(shape.json['content']);
    if (shape.type != ShapeType.text || content == null) return null;
    final before = plainContent(content);
    final next = replaceInContent(content, pattern, _replacement);
    if (identical(next, content)) return null;
    final text = plainContent(next);
    var edited = withContent(shape, next);
    // Until someone renames it, a text layer is named after its text.
    if (text.isNotEmpty && shape.name == layerNameOf(before)) {
      edited = edited.patched({'name': layerNameOf(text)}, touch: 'name-group');
    }
    return fitText(edited);
  }
}
