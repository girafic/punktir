import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'editor_controller.dart';
import 'fonts.dart';
import 'text_edit.dart';

/// Quick changes to the style of the selected texts, `text/shortcuts.cljs` in
/// Penpot. Each text starts from what it has now, even if they differ.
class TextStyles {
  TextStyles(this._editor);

  final EditorController _editor;

  bool get isPossible => _editor.selectedTexts.any((text) => !text.blocked);

  /// All selected texts, or the marked part of the one being edited.
  List<Json> get _each => [
    for (final content in _editor.selectedContents) commonTextAttrs([content]),
  ];

  static double _weightOf(Json values) =>
      double.tryParse('${values['fontWeight']}') ?? 400;

  static bool _isBold(Json values) => _weightOf(values) >= 600;
  static bool _isItalic(Json values) => values['fontStyle'] == 'italic';

  bool get isBold => _each.isNotEmpty && _each.every(_isBold);
  bool get isItalic => _each.isNotEmpty && _each.every(_isItalic);

  bool hasLine(String line) =>
      _each.isNotEmpty &&
      _each.every((values) => values['textDecoration'] == line);

  /// Returns a message if the font has no such style.
  String? toggleBold() {
    final on = !isBold;
    return _setFont(
      (values) => (weight: on ? 700 : 400, italic: _isItalic(values)),
      changes: (values) => _isBold(values) != on,
    );
  }

  String? toggleItalic() {
    final on = !isItalic;
    return _setFont(
      (values) => (weight: _weightOf(values), italic: on),
      changes: (values) => _isItalic(values) != on,
    );
  }

  /// [line] is `underline` or `line-through`. Only one of them is possible.
  void toggleLine(String line) => _editor.formatText(tr('Line'), {
    'textDecoration': hasLine(line) ? 'none' : line,
  });

  /// Larger or smaller by [step].
  void resize(double step) => _editor.formatEachText(tr('Font Size'), (values) {
    final size = values['fontSize'];
    if (size is! double) return null;
    return {'fontSize': textNumber((size + step).clamp(3, 1000))};
  }, mergeKey: 'font-size');

  /// Takes the style that comes closest.
  String? _setFont(
    ({double weight, bool italic}) Function(Json values) wanted, {
    required bool Function(Json values) changes,
  }) {
    String? notice;
    _editor.formatEachText(tr('Font Style'), (values) {
      if (!changes(values)) return null;
      final id = values['fontId'];
      final font =
          _editor.fonts['$id'] ??
          _editor.fonts
              .usedIn(_editor.document!)
              .where((font) => font.id == id)
              .firstOrNull;
      if (font == null) {
        notice = tr('The selection does not share one font.');
        return null;
      }
      final (:weight, :italic) = wanted(values);
      final attrs = nearestFont(
        [font],
        font.name,
        weight: weight,
        italic: italic,
      )!;
      if (_isBold(attrs) != weight >= 600 || _isItalic(attrs) != italic) {
        notice = tr('“{0}” has no matching style.', [font.name]);
        return null;
      }
      return attrs;
    });
    return notice;
  }
}
