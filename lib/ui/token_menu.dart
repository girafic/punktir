import 'dart:async';

import 'package:flutter/services.dart';

import '../editor/token_apply.dart';
import '../editor/token_editor.dart';
import '../editor/token_usage.dart';
import '../l10n/l10n.dart';
import '../model/shape.dart';
import '../model/tokens.dart';
import 'canvas_menu.dart';

/// Menu of a token: every place in the selection where it can be attached, then
/// what can be done with the token itself, `context_menu.cljs` in Penpot.
class TokenMenu {
  TokenMenu(
    this._tokens,
    this._token, {
    required this.onNotice,
    required this.onEdit,
    required this.canApply,
  }) : _usage = _tokens.usage;

  final TokenEditor _tokens;
  final DesignToken _token;
  final TokenUsage _usage;
  final ValueChanged<String> onNotice;

  /// `null` if the tokens cannot be changed here.
  final VoidCallback? onEdit;

  /// Off while a text is being edited or if the token has no valid value.
  final bool canApply;

  List<MenuEntry> get entries => [
    if (canApply) ..._places(_token.type),
    ...MenuEntry.block([
      if (onEdit case final onEdit?) ...[
        MenuEntry(tr('Edit token'), onEdit),
        MenuEntry(
          tr('Duplicate token'),
          () => _tell(_tokens.copy(_token)),
        ),
      ],
      MenuEntry(
        tr('Copy token path'),
        () => unawaited(Clipboard.setData(ClipboardData(text: _token.name))),
      ),
      if (onEdit != null)
        MenuEntry(tr('Delete token'), () => _tell(_tokens.remove(_token))),
    ]),
  ];

  void _tell(String? notice) {
    if (notice != null) onNotice(notice);
  }

  void _attach(Set<String> attrs, {Set<String> instead = const {}}) =>
      _tell(_tokens.attachTo(_token, attrs, instead: instead));

  void _detach(Set<String> attrs) => _tokens.detachFrom(_token.name, attrs);

  bool? _isOn(Set<String> attrs) => _usage.isOn(_token.name, attrs);

  List<MenuEntry> _places(TokenType? type) => switch (type) {
    null => const [],
    TokenType.color => [
      ..._one('fill', tr('Fill'), hint: tr('Color')),
      ..._one('strokeColor', tr('Stroke')),
    ],
    TokenType.borderRadius => _corners,
    TokenType.spacing => _spacing,
    TokenType.sizing => _sizing,
    TokenType.strokeWidth => _strokes,
    TokenType.dimension => _parts([
      [
        if (_sizing case final entries when entries.isNotEmpty)
          MenuEntry.group(TokenType.sizing.plural, entries),
        if (_spacing case final entries when entries.isNotEmpty)
          MenuEntry.group(TokenType.spacing.plural, entries),
      ],
      [
        if (_corners case final entries when entries.isNotEmpty)
          MenuEntry.group(TokenType.borderRadius.plural, entries),
      ],
      if (_strokes case final entries when entries.length > 1)
        [MenuEntry.group(TokenType.strokeWidth.plural, entries)]
      else
        _strokes,
      [..._one('x', 'X', hint: tr('Axis')), ..._one('y', 'Y')],
    ]),
    TokenType.number => [
      ..._one('rotation', TokenType.rotation.plural),
      ..._one('lineHeight', tr('Line height')),
    ],
    _ => [
      for (final target in targetsOf(type))
        ..._one(target.attrs.single, type.plural),
    ],
  };

  List<MenuEntry> get _corners => _allOrOne({
    'r1': tr('Top Left'),
    'r2': tr('Top Right'),
    'r4': tr('Bottom Left'),
    'r3': tr('Bottom Right'),
  }, hint: tr('Radius'));

  List<MenuEntry> get _sizing => _parts([
    _allOrOne({
      'width': tr('Width'),
      'height': tr('Height'),
    }, hint: tr('Size')),
    _allOrOne({
      'layoutItemMinW': tr('Min width'),
      'layoutItemMinH': tr('Min height'),
    }, hint: tr('Min. size')),
    _allOrOne({
      'layoutItemMaxW': tr('Max width'),
      'layoutItemMaxH': tr('Max height'),
    }, hint: tr('Max. size')),
  ]);

  List<MenuEntry> get _spacing => _parts([
    _allOrOne({
      'columnGap': tr('Column gap'),
      'rowGap': tr('Row gap'),
    }, hint: tr('Gaps')),
    _around({
      'p1': tr('Padding top'),
      'p2': tr('Padding right'),
      'p3': tr('Padding bottom'),
      'p4': tr('Padding left'),
    }, hint: tr('Paddings')),
    _around({
      'm1': tr('Margin top'),
      'm2': tr('Margin right'),
      'm3': tr('Margin bottom'),
      'm4': tr('Margin left'),
    }, hint: tr('Margins')),
  ]);

  /// Only boards and rectangles have a width for every side.
  List<MenuEntry> get _strokes {
    final hasSides = _tokens.shapes.every(
      (shape) =>
          shape.type == ShapeType.rect || shape.type == ShapeType.frame,
    );
    if (hasSides) {
      return _allOrOne({
        strokeSides[0]: tr('Top'),
        strokeSides[1]: tr('Right'),
        strokeSides[2]: tr('Bottom'),
        strokeSides[3]: tr('Left'),
      }, hint: TokenType.strokeWidth.plural);
    }
    return _one('strokeWidth', TokenType.strokeWidth.plural);
  }

  /// Groups of entries with a line between them.
  static List<MenuEntry> _parts(List<List<MenuEntry>> parts) => [
    for (final (index, part) in parts.where((p) => p.isNotEmpty).indexed)
      ...index == 0 ? part : MenuEntry.block(part),
  ];

  List<MenuEntry> _one(String attr, String label, {String hint = ''}) {
    if (!_usage.fits({attr})) return const [];
    final on = _isOn({attr}) != false;
    return [
      MenuEntry.choice(
        label,
        () => on ? _detach({attr}) : _attach({attr}),
        checked: on,
        hint: hint,
      ),
    ];
  }

  Map<String, String> _usable(Map<String, String> labels) => {
    for (final MapEntry(key: attr, value: label) in labels.entries)
      if (_usage.fits({attr})) attr: label,
  };

  /// All of them at once or one by one.
  List<MenuEntry> _allOrOne(Map<String, String> places, {required String hint}) {
    final labels = _usable(places);
    if (labels.isEmpty) return const [];
    final attrs = labels.keys.toSet();
    final all = _isOn(attrs) == true;
    return [
      _entryForAll(attrs, all, hint),
      for (final MapEntry(key: attr, value: label) in labels.entries)
        _entryForOne(attr, label, attrs, all, _isOn({attr}) != false),
    ];
  }

  MenuEntry _entryForAll(Set<String> attrs, bool all, String hint) =>
      MenuEntry.choice(
        trIn('sides', 'All'),
        () => all ? _detach(attrs) : _attach(attrs),
        checked: all,
        hint: hint,
      );

  /// If all have it, choosing one leaves it only there.
  MenuEntry _entryForOne(
    String attr,
    String label,
    Set<String> attrs,
    bool all,
    bool on,
  ) => MenuEntry.choice(
    label,
    () => all
        ? _attach({attr}, instead: _withWhole(attrs))
        : on
        ? _detach({attr})
        : _attach({attr}),
    checked: !all && on,
  );

  /// Older files have one entry for all sides of the stroke.
  static Set<String> _withWhole(Set<String> attrs) => {
    ...attrs,
    if (attrs.any(strokeSides.contains)) 'strokeWidth',
  };

  /// Four sides, also by pairs.
  List<MenuEntry> _around(Map<String, String> places, {required String hint}) {
    final labels = _usable(places);
    if (labels.isEmpty) return const [];
    final attrs = labels.keys.toSet();
    final [top, right, bottom, left] = places.keys.toList();
    final (x, y) = ({right, left}, {top, bottom});
    final all = _isOn(attrs) == true;
    final (onX, onY) = (!all && _isOn(x) == true, !all && _isOn(y) == true);
    MenuEntry pair(String label, Set<String> own, Set<String> rest, bool on) =>
        MenuEntry.choice(
          label,
          () => all
              ? _detach(rest)
              : on
              ? _detach(own)
              : _attach(own),
          checked: on,
        );
    return [
      _entryForAll(attrs, all, hint),
      pair(tr('Horizontal'), x, y, onX),
      pair(tr('Vertical'), y, x, onY),
      for (final MapEntry(key: attr, value: label) in labels.entries)
        _entryForOne(
          attr,
          label,
          attrs,
          all,
          !(x.contains(attr) ? onX : onY) && _isOn({attr}) != false,
        ),
    ];
  }
}
