import 'dart:ui';

import '../../editor/fonts.dart';
import '../../editor/palette.dart';
import '../../editor/text_edit.dart';
import '../../format/json_utils.dart';
import '../../model/shape.dart';
import '../../render/text_layout.dart';
import 'checks.dart';
import 'plugin_api.dart';
import 'shape_api.dart';
import 'wire.dart';

/// Texts, spans in them and fonts, after `text.cljs` and `fonts.cljs`.
class TextApi extends ApiPart {
  TextApi(super.api);

  /// Property of a text → key in the file.
  static const Map<String, String> _keys = {
    'fontId': 'fontId',
    'fontFamily': 'fontFamily',
    'fontVariantId': 'fontVariantId',
    'fontSize': 'fontSize',
    'fontWeight': 'fontWeight',
    'fontStyle': 'fontStyle',
    'lineHeight': 'lineHeight',
    'letterSpacing': 'letterSpacing',
    'textTransform': 'textTransform',
    'textDecoration': 'textDecoration',
    'direction': 'textDirection',
    'align': 'textAlign',
    'verticalAlign': 'verticalAlign',
  };

  static const Set<String> _transforms = {
    'uppercase',
    'capitalize',
    'lowercase',
    'none',
    'unset',
  };

  /// Content that this is about: the whole text or the span.
  Json? _content(PluginRef ref) {
    final shape = api.shapeOf(ref);
    final content = asJson(shape?.json['content']);
    if (content == null || ref.kind != 'textRange') return content;
    return sliceContent(content, _start(ref), _end(ref));
  }

  static int _start(PluginRef ref) => (ref.data['s'] as num).toInt();
  static int _end(PluginRef ref) => (ref.data['e'] as num).toInt();

  // --- Reading ------------------------------------------------------------

  @override
  Object? read(PluginRef ref, String name) {
    switch (ref.kind) {
      case 'font':
        return _readFont(ref, name);
      case 'fontVariant':
        return _readVariant(ref, name);
      case 'fontsContext':
        final fonts = [...editor.fonts.fonts]
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
        return [for (final font in fonts) _fontRef(font)];
    }
    final content = _content(ref);
    if (content == null) return null;
    if (_keys[name] case final key?) {
      final attrs = commonTextAttrs([content]);
      return switch (attrs[key]) {
        final num number => textNumber(number.toDouble()),
        null when !attrs.containsKey(key) => 'mixed',
        final value => value,
      };
    }
    switch (name) {
      case 'characters':
        return plainContent(content);
      case 'fills':
        final fills = commonTextFills(content);
        return fills == null ? 'mixed' : [for (final fill in fills) showPaint(fill)];
      case 'growType':
        return api.shapeOf(ref)!.json['growType'] ?? 'fixed';
      case 'textBounds':
        final shape = api.shapeOf(ref)!;
        return ShapeApi.rectJson(
          shape.selrect.topLeft & TextLayout.measure(shape),
        );
      case 'shape':
        return api.refOf(ref.id, api.pageOf(ref));
      default:
        ApiPart.unknown(ref, name);
    }
  }

  // --- Writing ------------------------------------------------------------

  @override
  void write(PluginRef ref, String name, Object? value) {
    api.needShape(ref);
    switch (name) {
      case 'characters':
        if (value is! String || value.isEmpty) throw NotValid(name, value);
        api.needWrite(name, on: ref);
        _edit(ref, (content) => editContent(content, _lines(value)));
      case 'growType':
        final type = needOneOf(name, value, const {
          'auto-width',
          'auto-height',
          'fixed',
        });
        api.needWrite(name, on: ref);
        api.update(
          ref,
          (shape) => fitText(
            shape.patched({'growType': type}, touch: 'text-font-group'),
          ),
        );
      case 'fills':
        final fills = parseFills(name, value);
        api.needWrite(name, on: ref);
        format(ref, {'fills': fills});
      default:
        final code = name == 'direction' && ref.kind == 'shape'
            ? 'textDirection'
            : name;
        if (!_keys.containsKey(name)) ApiPart.unknown(ref, name);
        final attrs = attrsFor(
          code,
          name,
          value,
          now: (key) => read(ref, key),
        );
        api.needWrite(code, on: ref);
        format(ref, attrs);
    }
  }

  static String _lines(String text) =>
      text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  /// Attributes that set [name] to [value]. [now] reads what currently applies.
  Json attrsFor(
    String code,
    String name,
    Object? value, {
    required Object? Function(String name) now,
  }) {
    final font = switch (now('fontId')) {
      final String id => editor.fonts[id],
      _ => null,
    };
    switch (name) {
      case 'fontId':
        final wanted = value is String ? editor.fonts[value] : null;
        if (wanted == null) throw NotValid(code, value);
        return wanted.attrsFor(wanted.regular);
      case 'fontFamily':
        final wanted = editor.fonts.fonts
            .where((font) => font.family == value)
            .firstOrNull;
        if (wanted == null) throw NotValid(code, value);
        return wanted.attrsFor(wanted.regular);
      case 'fontVariantId':
        final variant = font?.variants.where((v) => v.id == value).firstOrNull;
        if (variant == null) throw NotValid(code, value);
        return _variantAttrs(font!, variant);
      case 'fontWeight':
        final weight = describeValue(value ?? '');
        final cuts = [
          for (final variant in font?.variants ?? const <FontVariant>[])
            if ('${variant.weight}' == weight) variant,
        ];
        if (cuts.isEmpty) {
          final weights = {
            for (final variant in font?.variants ?? const <FontVariant>[])
              variant.weight,
          }.toList()..sort();
          throw NotValid(
            code,
            "Font weight '$weight' not supported for the current font"
            '${weights.isEmpty ? '' : '. Supported weights: ${weights.join(', ')}'}',
          );
        }
        final italic = now('fontStyle') == 'italic';
        return _variantAttrs(
          font!,
          cuts.where((v) => v.italic == italic).firstOrNull ?? cuts.first,
        );
      case 'fontStyle':
        final cuts = [
          for (final variant in font?.variants ?? const <FontVariant>[])
            if (_styleOf(variant) == value) variant,
        ];
        if (cuts.isEmpty) {
          throw NotValid(
            code,
            "Font style '${describeValue(value)}' not supported for the "
            'current font',
          );
        }
        final weight = now('fontWeight');
        return _variantAttrs(
          font!,
          cuts.where((v) => '${v.weight}' == weight).firstOrNull ?? cuts.first,
        );
      case 'fontSize':
        return {'fontSize': needTextNumber(code, value, 3, 1000)};
      case 'lineHeight' || 'letterSpacing':
        return {name: needTextNumber(code, value, -200, 200)};
      case 'textTransform':
        return {name: needOneOf(code, value, _transforms)};
      case 'textDecoration':
        return {
          name: needOneOf(code, value, const {
            'underline',
            'line-through',
            'none',
          }),
        };
      case 'direction':
        return {
          'textDirection': needOneOf(code, value, const {'ltr', 'rtl'}),
        };
      case 'align':
        return {
          'textAlign': needOneOf(code, value, const {
            'left',
            'center',
            'right',
            'justify',
          }),
        };
      case 'verticalAlign':
        return {
          name: needOneOf(code, value, const {'top', 'center', 'bottom'}),
        };
      default:
        throw NotValid(code, value);
    }
  }

  /// Sets attributes on the whole text or on the span.
  void format(PluginRef ref, Json attrs) {
    // Own values detach the typography from the library.
    final all = {
      if (attrs.keys.any(_styled.contains)) ...const {
        'typographyRefId': null,
        'typographyRefFile': null,
      },
      ...attrs,
    };
    _edit(
      ref,
      (content) => formatContent(
        content,
        all,
        range: ref.kind == 'textRange'
            ? (start: _start(ref), end: _end(ref))
            : null,
      ),
    );
  }

  static const Set<String> _styled = {
    'fontId',
    'fontVariantId',
    'fontSize',
    'lineHeight',
    'letterSpacing',
    'textTransform',
  };

  void _edit(PluginRef ref, Json Function(Json content) edit) => api.update(
    ref,
    (shape) => fitText(
      withContent(shape, edit(asJson(shape.json['content'])!)),
    ),
  );

  // --- Methods ------------------------------------------------------------

  @override
  Object? call(PluginRef ref, String name, List<Object?> arguments) {
    Object? arg(int index) => arguments.elementAtOrNull(index);
    switch (name) {
      case 'getRange':
        final shape = api.needShape(ref);
        if (shape.type != ShapeType.text) {
          throw const NotValid('getRange-shape', 'shape is not text');
        }
        final start = needInt('getRange-start', arg(0), min: 0);
        final end = needInt('getRange-end', arg(1));
        if (start > end) throw NotValid('getRange-start', start);
        final length = plainText(shape).length;
        return ref.part('textRange', {
          's': start,
          'e': end < length ? end : length,
        });
      case 'applyTypography':
        final shape = api.needShape(ref);
        final typography = api.libraries.itemOf(arg(0), 'libraryTypography');
        if (typography == null) {
          throw NotValid('applyTypography-typography', arg(0));
        }
        if (shape.type != ShapeType.text) {
          throw NotValid('applyTypography-shape', ref.data['t']);
        }
        api.needWrite(name, on: ref);
        applyTypography(ref, arg(0)! as PluginRef);
        return undefined;
      case 'applyToText' || 'applyToRange':
        final target = arg(0);
        final kind = name == 'applyToText' ? 'shape' : 'textRange';
        if (target is! PluginRef ||
            target.kind != kind ||
            api.shapeOf(target)?.type != ShapeType.text) {
          throw NotValid(name, target);
        }
        api.needWrite(name, on: target);
        final font = editor.fonts[ref.id]!;
        final variant = arg(1);
        if (variant != null &&
            (variant is! PluginRef ||
                variant.kind != 'fontVariant' ||
                variant.data['o'] != ref.id)) {
          throw NotValid(name, variant);
        }
        final cut = variant is PluginRef
            ? font.variants.firstWhere((v) => v.id == variant.id)
            : font.regular;
        format(target, font.attrsFor(cut));
        return undefined;
      case 'findById' ||
          'findByName' ||
          'findAllById' ||
          'findAllByName':
        final text = needText(name, arg(0)).toLowerCase();
        final found = [
          for (final font in editor.fonts.fonts)
            if ((name.endsWith('Id') ? font.id : font.name)
                .toLowerCase()
                .contains(text))
              _fontRef(font),
        ];
        return name.startsWith('findAll') ? found : found.firstOrNull;
      default:
        ApiPart.unknown(ref, name);
    }
  }

  void applyTypography(PluginRef ref, PluginRef typography) => _edit(
    ref,
    (content) => formatContent(
      content,
      typographyAttrs(
        api.libraries.itemOf(typography, 'libraryTypography')!,
        typography.file,
      ),
      range: ref.kind == 'textRange'
          ? (start: _start(ref), end: _end(ref))
          : null,
    ),
  );

  // --- Fonts --------------------------------------------------------------

  static String _styleOf(FontVariant variant) =>
      variant.italic ? 'italic' : 'normal';

  static Json _variantAttrs(FontFamily font, FontVariant variant) =>
      font.attrsFor(variant)
        ..remove('fontId')
        ..remove('fontFamily');

  static PluginRef _fontRef(FontFamily font) =>
      PluginRef('font', {'i': font.id});

  Object? _readFont(PluginRef ref, String name) {
    final font = editor.fonts[ref.id];
    if (font == null) return null;
    return switch (name) {
      'name' => font.name,
      'variants' => [
        for (final variant in font.variants)
          PluginRef('fontVariant', {'i': variant.id, 'o': font.id}),
      ],
      _ => font.attrsFor(font.regular)[name],
    };
  }

  Object? _readVariant(PluginRef ref, String name) {
    final font = editor.fonts['${ref.data['o']}'];
    final variant = font?.variants.where((v) => v.id == ref.id).firstOrNull;
    if (variant == null) return null;
    return name == 'name' ? variant.label : font!.attrsFor(variant)[name];
  }
}
