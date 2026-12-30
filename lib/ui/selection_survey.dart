import 'dart:async';

import 'package:flutter/foundation.dart';

import '../editor/editor_controller.dart';
import '../editor/shape_colors.dart';
import '../editor/text_edit.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/shape.dart';
import 'selection_memo.dart';

/// What the texts in the selection have in common.
class SelectionTexts {
  const SelectionTexts({
    required this.values,
    required this.growType,
    required this.typography,
  });

  /// See [commonTextAttrs].
  final Json values;

  /// `null` if they differ.
  final Object? growType;

  /// Token for the whole typography.
  final ({String? name, bool isMixed}) typography;
}

/// What the sidebar can only tell after a look at everything in the selection,
/// boards and groups included: its texts and its colors.
///
/// Usually that is there right away. With thousands of layers it comes in
/// slices, between the frames and only once the selection has come to rest, so
/// that nothing stops for it.
class SelectionSurvey extends ChangeNotifier {
  SelectionSurvey(this._editor);

  /// Up to so many layers are looked at in one go.
  @visibleForTesting
  static int atOnce = 2000;

  static const Duration _rest = Duration(milliseconds: 150);
  static const Duration _slice = Duration(milliseconds: 5);

  final EditorController _editor;

  /// `null` without texts, and as long as they are not known.
  SelectionTexts? get texts => _texts;
  SelectionTexts? _texts;

  List<UsedColor> get colors => _colors;
  List<UsedColor> _colors = const [];

  /// Whether there is too much for one go.
  bool get isLarge => _isLarge;
  bool _isLarge = false;

  final SelectionMemo<({SelectionTexts? texts})> _textMemo = SelectionMemo();
  final SelectionMemo<List<UsedColor>> _colorMemo = SelectionMemo();
  Set<String>? _measured;

  // What a large selection has been looked at for, or is being looked at.
  Set<String>? _selection;
  PenpotPage? _page;
  Timer? _timer;

  /// Brings it up to date with the editor. The sidebar calls it before it is
  /// built.
  void look() {
    final (page, selection) = (_editor.page, _editor.selection);
    if (page == null || selection.isEmpty) return _forget();
    if (!identical(selection, _measured)) {
      _measured = selection;
      _isLarge = _exceeds(page, selection, atOnce);
    }
    if (!_isLarge) {
      _timer?.cancel();
      _selection = null;
      _page = null;
      _texts = _editor.editingTextId != null
          ? _look(page, _TextSurvey(_editor)).result
          : _textMemo
                .of(
                  _editor,
                  () => (texts: _look(page, _TextSurvey(_editor)).result),
                )
                .texts;
      // Goes through everything, so not while something is dragged.
      _colors = _colorMemo.of(
        _editor,
        () => _look(page, _ColorSurvey()).result,
        rests: true,
      );
      return;
    }
    if (identical(selection, _selection)) {
      if (identical(page, _page) || _editor.isInteracting) return;
      if (SelectionMemo.onlyMoved(_page!, page)) {
        _page = page;
        return;
      }
      // What was found before stays until there is something new.
    } else {
      _texts = null;
      _colors = const [];
    }
    _selection = selection;
    _page = page;
    _timer?.cancel();
    _timer = Timer(_rest, () => _begin(page));
  }

  void _forget() {
    _timer?.cancel();
    _selection = null;
    _page = null;
    _texts = null;
    _colors = const [];
    _isLarge = false;
  }

  static bool _exceeds(PenpotPage page, Set<String> selection, int most) {
    var count = selection.length;
    final open = [...selection];
    while (count <= most && open.isNotEmpty) {
      final children = page[open.removeLast()]?.children ?? const [];
      count += children.length;
      open.addAll(children);
    }
    return count > most;
  }

  S _look<S extends _Survey>(PenpotPage page, S survey) {
    for (final (shape, isReachable) in _content(page)) {
      survey.add(shape, isReachable: isReachable);
    }
    return survey;
  }

  void _begin(PenpotPage page) {
    final texts = _TextSurvey(_editor);
    final colors = _ColorSurvey();
    final content = _content(page).iterator;
    void work() {
      // The pointer has priority.
      if (_editor.isInteracting) {
        _timer = Timer(_rest, work);
        return;
      }
      final watch = Stopwatch()..start();
      while (watch.elapsed < _slice) {
        for (var i = 0; i < 16; i++) {
          if (!content.moveNext()) {
            _texts = texts.result;
            _colors = colors.result;
            notifyListeners();
            return;
          }
          final (shape, isReachable) = content.current;
          texts.add(shape, isReachable: isReachable);
          colors.add(shape, isReachable: isReachable);
        }
      }
      _timer = Timer(Duration.zero, work);
    }

    work();
  }

  /// Everything in the selection, each shape once, and whether the selection
  /// stands for it too: only groups and boards let through to their content.
  Iterable<(Shape, bool)> _content(PenpotPage page) sync* {
    final selection = _editor.selection;
    final roots = _editor.topmostSelected;
    // A single board has a panel of its own, without its texts.
    final isThrough =
        selection.length > 1 || roots.firstOrNull?.type == ShapeType.group;
    for (final root in roots) {
      final open = [(root.id, true)];
      while (open.isNotEmpty) {
        final (id, isOpen) = open.removeLast();
        final shape = page[id];
        if (shape == null) continue;
        final isReachable = isOpen || selection.contains(id);
        yield (shape, isReachable);
        final goesOn =
            isThrough &&
            isReachable &&
            (shape.type == ShapeType.group || shape.type == ShapeType.frame);
        for (final child in shape.children.reversed) {
          open.add((child, goesOn));
        }
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

abstract interface class _Survey {
  void add(Shape shape, {required bool isReachable});
}

class _TextSurvey implements _Survey {
  _TextSurvey(this._editor);

  final EditorController _editor;
  final CommonTextAttrs _values = CommonTextAttrs();
  final Set<Object> _growTypes = {};
  final Set<Object?> _typographies = {};

  @override
  void add(Shape shape, {required bool isReachable}) {
    if (!isReachable || shape.type != ShapeType.text) return;
    // It does not matter where the shape lies.
    final json = shape.form.json;
    if (_editor.shownContentOf(shape) case final content?) {
      _values.add(content);
    }
    _growTypes.add(json['growType'] as Object? ?? 'fixed');
    final token = asJson(json['appliedTokens'])?['typography'];
    _typographies.add(token is String ? token : null);
  }

  SelectionTexts? get result => _growTypes.isEmpty
      ? null
      : SelectionTexts(
          values: _values.result,
          growType: _growTypes.length == 1 ? _growTypes.single : null,
          typography: _typographies.length == 1
              ? (name: _typographies.single as String?, isMixed: false)
              : (name: null, isMixed: true),
        );
}

class _ColorSurvey implements _Survey {
  final ColorCollector _colors = ColorCollector();

  @override
  void add(Shape shape, {required bool isReachable}) => _colors.add(shape);

  List<UsedColor> get result => _colors.result;
}
