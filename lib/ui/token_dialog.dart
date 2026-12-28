import 'dart:async';

import 'package:flutter/widgets.dart';

import '../editor/editor_controller.dart';
import '../editor/token_editor.dart';
import '../editor/token_values.dart';
import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/css_color.dart';
import '../model/token_tree.dart';
import '../model/tokens.dart';
import 'color_picker.dart';
import 'controls.dart';
import 'dialogs.dart';
import 'theme.dart';

/// Creates a token or changes it. Below the value is what results from it.
class TokenDialog extends StatefulWidget {
  const TokenDialog({
    super.key,
    required this.controller,
    required this.set,
    this.type,
    this.token,
    this.onSaved,
  });

  final EditorController controller;

  /// Set that contains it. If it does not exist yet, saving creates it.
  final String set;

  /// Kind of a new token, can be chosen if not given.
  final TokenType? type;

  /// Token to edit.
  final DesignToken? token;

  /// Gets the kind of the token.
  final ValueChanged<TokenType>? onSaved;

  @override
  State<TokenDialog> createState() => _TokenDialogState();
}

class _TokenDialogState extends State<TokenDialog> {
  late TokenType _type = widget.token?.type ?? widget.type ?? TokenType.color;
  late String _name = widget.token?.name ?? '';
  late String _description = widget.token?.description ?? '';

  /// Value as text, for composite kinds a reference.
  String _text = '';

  /// Parts of a typography.
  Map<String, String> _style = const {};
  List<_ShadowForm> _shadows = const [];

  /// Whether a composite value consists of a reference.
  bool _reference = false;
  String? _error;

  TokenEditor get _tokens => widget.controller.tokens;
  bool get _isComposite =>
      _type == TokenType.typography || _type == TokenType.shadow;
  DesignToken? get _old => widget.token;

  static String _plain(Object? value) => switch (value) {
    null => '',
    final List<Object?> list => list.join(', '),
    _ => '$value',
  };

  @override
  void initState() {
    super.initState();
    final value = widget.token?.value;
    _reference = _isComposite && value is String;
    if (_type == TokenType.typography && value is Map) {
      _style = {
        for (final MapEntry(key: part, value: aliases)
            in typographyParts.entries)
          part: _plain(
            [part, ...aliases].map((k) => value[k]).nonNulls.firstOrNull,
          ),
      };
    } else if (_type == TokenType.shadow && value is! String) {
      _shadows = [
        for (final shadow
            in value is Map ? [asJson(value)!] : asJsonList(value))
          _ShadowForm.of(shadow),
      ];
      if (_shadows.isEmpty) _shadows = const [_ShadowForm()];
    } else {
      _text = _plain(value);
    }
  }

  /// Value in the notation of the file. Empty things are missing.
  Object get _value {
    if (_isComposite && _reference) return _text.trim();
    return switch (_type) {
      TokenType.typography => {
        for (final MapEntry(key: part, value: text) in _style.entries)
          if (text.trim().isNotEmpty)
            part: part == 'fontFamilies' ? _families(text) : text.trim(),
      },
      TokenType.shadow => [for (final shadow in _shadows) shadow.json],
      TokenType.fontFamily => _families(_text),
      _ => _text.trim(),
    };
  }

  static List<String> _families(String text) => [
    for (final name in text.split(','))
      if (name.trim().isNotEmpty) name.trim(),
  ];

  bool get _isEmpty => switch (_value) {
    final String text => text.isEmpty,
    final List<Object?> list => list.isEmpty,
    final Map<Object?, Object?> map => map.isEmpty,
    _ => false,
  };

  ResolvedToken get _resolved {
    final library = _tokens.library;
    return resolveToken(
      {...library.active, ...?library[widget.set]?.tokens},
      DesignToken(
        set: widget.set,
        name: _name.trim().isEmpty ? ' ' : _name.trim(),
        typeName: _type.fileName,
        json: {r'$value': _value},
      ),
    );
  }

  Future<void> _save() async {
    PpTextField.commitActive();
    if (_isEmpty) return setState(() => _error = tr('The value is missing.'));
    final name = _name.trim();
    final old = _old;
    var remap = true;
    if (old != null && old.name != name && _tokens.isUsed({old.name})) {
      final blocker = _tokens.library.tokenNameBlocker(
        widget.set,
        name,
        old: old.name,
      );
      if (blocker != null) return setState(() => _error = blocker);
      final answer = await askToRemap(context, old: old.name, name: name);
      if (answer == null || !mounted) return;
      remap = answer;
    }
    final reason = _tokens.save(
      widget.set,
      name: name,
      type: _type,
      value: _value,
      description: _description.trim(),
      old: old,
      remap: remap,
    );
    if (reason != null) return setState(() => _error = reason);
    widget.onSaved?.call(_type);
    unawaited(Navigator.of(context).maybePop());
  }

  void _change(VoidCallback update) => setState(() {
    update();
    _error = null;
  });

  @override
  Widget build(BuildContext context) {
    final theme = PpTheme.of(context);
    final old = _old;
    final others = old == null || _name.trim() == old.name
        ? const <String>[]
        : _tokens.library.otherSetsWith(old.set, old.name);
    final result = _isEmpty ? null : _resolved;
    return PpDialog(
      title: old != null
          ? tr('Edit {0} token', [_type.label])
          : tr('Create new {0} token', [_type.label]),
      width: 420,
      actions: [
        if (old != null)
          PpButton(
            label: tr('Delete'),
            onTap: () {
              _tokens.remove(old);
              unawaited(Navigator.of(context).maybePop());
            },
          ),
        PpButton(
          label: tr('Cancel'),
          onTap: () => unawaited(Navigator.of(context).maybePop()),
        ),
        PpButton(label: tr('Save'), primary: true, onTap: _save),
      ],
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.token == null && widget.type == null)
              _field(
                tr('Type'),
                PpSelect(
                  label: tr('Type'),
                  value: _type.label,
                  options: () => [
                    for (final type in TokenType.values)
                      PpOption(type.name, type.label),
                  ],
                  onSelected: (option) => _change(() {
                    _type = TokenType.values.byName(option.id);
                    _reference = false;
                    if (_type == TokenType.shadow && _shadows.isEmpty) {
                      _shadows = const [_ShadowForm()];
                    }
                  }),
                ),
              ),
            _field(
              tr('Name'),
              PpTextField(
                value: _name,
                hint: tr('Enter {0} token name', [_type.label]),
                autofocus: true,
                onChanged: (text) => _change(() => _name = text),
                onSubmitted: (text) => _change(() => _name = text),
              ),
              hint: others.isNotEmpty
                  ? tr(
                      'Has the same name in {0} and is renamed there as well.',
                      [
                        others.map((s) => tr('“{0}”', [s])).join(', '),
                      ],
                    )
                  : _name.isEmpty
                  ? tr('Dots create groups, for example color.button.border')
                  : null,
            ),
            if (_isComposite)
              Padding(
                padding: const EdgeInsets.only(bottom: Sp.m),
                child: PpCheck(
                  label: tr('Use a reference'),
                  value: _reference,
                  onChanged: (value) => _change(() => _reference = value),
                ),
              ),
            if (_isComposite && !_reference)
              ..._type == TokenType.typography
                  ? _styleFields()
                  : _shadowFields()
            else
              _field(
                tr('Value'),
                _textField(
                  _text,
                  (text) => _text = text,
                  color: _type == TokenType.color,
                ),
                hint: _hint,
              ),
            if (result != null)
              Padding(
                padding: const EdgeInsets.only(bottom: Sp.m),
                child: Text(
                  result.error ?? tr('Resolved value: {0}', [result.label]),
                  style: theme.type.bodySmallMuted.copyWith(
                    color: result.error == null
                        ? null
                        : theme.colors.foregroundError,
                  ),
                ),
              ),
            _field(
              tr('Description'),
              PpTextField(
                value: _description,
                onChanged: (text) => _change(() => _description = text),
                onSubmitted: (text) => _change(() => _description = text),
              ),
            ),
            if (_error case final error?)
              Text(
                error,
                style: theme.type.bodySmall.copyWith(
                  color: theme.colors.foregroundError,
                ),
              ),
          ],
        ),
      ),
    );
  }

  String? get _hint => _reference
      ? tr('In curly brackets, for example {font.title}')
      : switch (_type) {
          TokenType.color => tr(
            '#ff8800, {color.accent}, rgba({color.accent}, 0.5) or '
            'lighten({color.accent}, 0.2)',
          ),
          TokenType.opacity => tr('0.5, 50% or a reference'),
          TokenType.fontFamily => tr('One font or several separated by commas'),
          TokenType.fontWeight => tr('400, bold or 700 italic'),
          TokenType.textCase => tr('none, uppercase, lowercase or capitalize'),
          TokenType.textDecoration => tr('none, underline or strike-through'),
          _ => tr('16, 1rem, {base} * 2 or round({base} / 3)'),
        };

  Widget _field(String label, Widget child, {String? hint}) {
    final type = PpTheme.of(context).type;
    return Padding(
      padding: const EdgeInsets.only(bottom: Sp.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: type.bodySmallMuted),
          const SizedBox(height: Sp.xs),
          child,
          if (hint != null) ...[
            const SizedBox(height: Sp.xs),
            Text(hint, style: type.bodySmallMuted),
          ],
        ],
      ),
    );
  }

  Widget _textField(
    String value,
    ValueChanged<String> onText, {
    bool color = false,
  }) => PpTextField(
    value: value,
    leading: color ? _colorButton(value, onText) : null,
    onChanged: (text) => _change(() => onText(text)),
    onSubmitted: (text) => _change(() => onText(text)),
  );

  Widget _colorButton(String value, ValueChanged<String> onText) {
    // A reference shows its color too, choosing replaces it.
    final shown = value.trim().isEmpty
        ? null
        : resolveToken(
            {
              ..._tokens.library.active,
              ...?_tokens.library[widget.set]?.tokens,
            },
            DesignToken(
              set: widget.set,
              name: ' ',
              typeName: TokenType.color.fileName,
              json: {r'$value': value},
            ),
          ).value;
    var now = shown is CssColor ? shown : (hex: '#000000', opacity: 1.0);
    void pick(CssColor next) {
      now = next;
      _change(() => onText(cssColorText(next.hex, next.opacity)));
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Sp.s),
      child: Builder(
        builder: (anchor) => Semantics(
          button: true,
          label: tr('Select color'),
          child: GestureDetector(
            onTap: () => unawaited(
              showColorPicker(
                anchor,
                color: parseHexColor(now.hex, now.opacity)!,
                palette: widget.controller.palette,
                onColor: (hex, {gesture}) =>
                    pick((hex: hex, opacity: now.opacity)),
                onOpacity: (opacity, {gesture}) =>
                    pick((hex: now.hex, opacity: opacity)),
              ),
            ),
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: shown is CssColor
                    ? parseHexColor(shown.hex, shown.opacity)
                    : null,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: PpTheme.of(context).colors.accentDefault,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Map<String, String> get _partLabels => {
    'fontFamilies': tr('Font family'),
    'fontSizes': tr('Size'),
    'fontWeights': tr('Weight'),
    'lineHeights': tr('Line height'),
    'letterSpacing': tr('Letter Spacing'),
    'textCase': tr('Text case'),
    'textDecoration': tr('Decoration'),
  };

  static Widget _pair(Widget a, [Widget? b]) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: a),
      const SizedBox(width: Sp.s),
      Expanded(child: b ?? const SizedBox()),
    ],
  );

  List<Widget> _styleFields() {
    Widget part(String key) => _field(
      _partLabels[key]!,
      _textField(_style[key] ?? '', (text) => _style = {..._style, key: text}),
    );
    return [
      part('fontFamilies'),
      _pair(part('fontSizes'), part('fontWeights')),
      _pair(part('lineHeights'), part('letterSpacing')),
      _pair(part('textCase'), part('textDecoration')),
    ];
  }

  List<Widget> _shadowFields() {
    void set(int index, _ShadowForm next) => _shadows = [
      for (final (i, shadow) in _shadows.indexed) i == index ? next : shadow,
    ];
    return [
      for (final (i, shadow) in _shadows.indexed) ...[
        if (_shadows.length > 1)
          Row(
            children: [
              Expanded(child: PpHeadline(tr('Shadow {0}', [i + 1]))),
              PpIconButton(
                icon: 'remove',
                label: tr('Remove shadow {0}', [i + 1]),
                onTap: () => _change(
                  () => _shadows = [
                    for (final (j, other) in _shadows.indexed)
                      if (j != i) other,
                  ],
                ),
              ),
            ],
          ),
        _pair(
          _field(
            'X',
            _textField(shadow.x, (t) => set(i, shadow.copyWith(x: t))),
          ),
          _field(
            'Y',
            _textField(shadow.y, (t) => set(i, shadow.copyWith(y: t))),
          ),
        ),
        _pair(
          _field(
            tr('Blur'),
            _textField(shadow.blur, (t) => set(i, shadow.copyWith(blur: t))),
          ),
          _field(
            tr('Spread'),
            _textField(
              shadow.spread,
              (t) => set(i, shadow.copyWith(spread: t)),
            ),
          ),
        ),
        _field(
          tr('Color'),
          _textField(
            shadow.color,
            (t) => set(i, shadow.copyWith(color: t)),
            color: true,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: Sp.m),
          child: PpCheck(
            label: tr('Inner shadow'),
            value: shadow.inset,
            onChanged: (value) =>
                _change(() => set(i, shadow.copyWith(inset: value))),
          ),
        ),
      ],
      Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(bottom: Sp.m),
          child: PpButton(
            label: tr('Add Shadow'),
            onTap: () =>
                _change(() => _shadows = [..._shadows, const _ShadowForm()]),
          ),
        ),
      ),
    ];
  }
}

/// A shadow in the form, everything as text.
class _ShadowForm {
  const _ShadowForm({
    this.x = '0',
    this.y = '4',
    this.blur = '8',
    this.spread = '0',
    this.color = 'rgba(0, 0, 0, 0.2)',
    this.inset = false,
  });

  factory _ShadowForm.of(Json json) => _ShadowForm(
    x: '${json['offsetX'] ?? json['x'] ?? 0}',
    y: '${json['offsetY'] ?? json['y'] ?? 0}',
    blur: '${json['blur'] ?? 0}',
    spread: '${json['spread'] ?? 0}',
    color: '${json['color'] ?? '#000000'}',
    inset: json['inset'] == true || json['type'] == 'innerShadow',
  );

  final String x;
  final String y;
  final String blur;
  final String spread;
  final String color;
  final bool inset;

  Json get json => {
    'offsetX': x.trim(),
    'offsetY': y.trim(),
    'blur': blur.trim(),
    'spread': spread.trim(),
    'color': color.trim(),
    'inset': inset,
  };

  _ShadowForm copyWith({
    String? x,
    String? y,
    String? blur,
    String? spread,
    String? color,
    bool? inset,
  }) => _ShadowForm(
    x: x ?? this.x,
    y: y ?? this.y,
    blur: blur ?? this.blur,
    spread: spread ?? this.spread,
    color: color ?? this.color,
    inset: inset ?? this.inset,
  );
}

/// Asks whether what refers to renamed tokens follows, like
/// `remapping_modal.cljs` in Penpot. `null` if it is all off.
Future<bool?> askToRemap(
  BuildContext context, {
  required String old,
  required String name,
  bool isGroup = false,
}) => showPpPopover<bool>(
  context,
  barrier: const Color(0x99000000),
  builder: (context) => PpDialog(
    title: isGroup
        ? tr('Rename “{0}” to “{1}” and remap all tokens in this group?', [
            old,
            name,
          ])
        : tr('Remap all tokens that use “{0}” to “{1}”?', [old, name]),
    text: isGroup
        ? tr(
            'This will update all tokens and references that use the old tokens '
            'name.',
          )
        : tr(
            'This will change all layers and references that use the old token '
            'name.',
          ),
    actions: [
      PpButton(
        label: tr("Don't remap"),
        onTap: () => Navigator.of(context).pop(false),
      ),
      PpButton(
        label: tr('Remap tokens'),
        primary: true,
        onTap: () => Navigator.of(context).pop(true),
      ),
    ],
  ),
);

/// Renames a group of tokens, or with [copy] duplicates it.
class TokenGroupDialog extends StatefulWidget {
  const TokenGroupDialog({
    super.key,
    required this.tokens,
    required this.set,
    required this.type,
    required this.path,
    this.copy = false,
  });

  final TokenEditor tokens;
  final String set;

  /// Only tokens of this kind are meant, others can have the same group.
  final TokenType type;
  final String path;
  final bool copy;

  @override
  State<TokenGroupDialog> createState() => _TokenGroupDialogState();
}

class _TokenGroupDialogState extends State<TokenGroupDialog> {
  late final String _old = widget.path.substring(
    widget.path.lastIndexOf('.') + 1,
  );
  late String _name = widget.copy ? '$_old-copy' : _old;
  String? _error;

  Future<void> _save() async {
    PpTextField.commitActive();
    final TokenGroupDialog(:tokens, :set, :type, :path, :copy) = widget;
    final name = _name.trim();
    if (name == _old) return;
    final blocker = name.isEmpty
        ? tr('The name is missing.')
        : tokens.groupBlocker(set, type, path, name, copy: copy);
    if (blocker != null) return setState(() => _error = blocker);
    var remap = true;
    if (!copy && tokens.isUsed(tokens.namesIn(set, type, path))) {
      final answer = await askToRemap(
        context,
        old: _old,
        name: name,
        isGroup: true,
      );
      if (answer == null || !mounted) return;
      remap = answer;
    }
    final reason = copy
        ? tokens.copyGroup(set, type, path, name)
        : tokens.renameGroup(set, type, path, name, remap: remap);
    if (reason != null) return setState(() => _error = reason);
    unawaited(Navigator.of(context).maybePop());
  }

  void _change(String text) => setState(() {
    _name = text;
    _error = null;
  });

  @override
  Widget build(BuildContext context) {
    final PpTheme(:colors, :type) = PpTheme.of(context);
    final name = _name.trim();
    return PpDialog(
      title: widget.copy
          ? tr('Duplicate Tokens Group')
          : tr('Rename Tokens Group'),
      actions: [
        PpButton(
          label: tr('Cancel'),
          onTap: () => unawaited(Navigator.of(context).maybePop()),
        ),
        PpButton(
          label: widget.copy ? tr('Duplicate') : tr('Rename'),
          primary: true,
          onTap: name.isEmpty || name == _old ? null : _save,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Sp.xs,
        children: [
          Text(tr('Name'), style: type.bodySmallMuted),
          PpTextField(
            value: _name,
            autofocus: true,
            onChanged: _change,
            onSubmitted: _change,
            onEnter: _save,
          ),
          if (!widget.copy)
            Text(
              tr(
                'Your tokens will automatically be renamed to '
                '{0}.(suffix).(tokenName)',
                [TokenNode.renamed(widget.path, name, widget.path)],
              ),
              style: type.bodySmallMuted,
            ),
          if (_error case final error?)
            Text(
              error,
              style: type.bodySmall.copyWith(color: colors.foregroundError),
            ),
        ],
      ),
    );
  }
}
