import 'dart:ui' show Color;

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import '../model/document.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import '../model/text_content.dart';
import 'css.dart';
import 'css_values.dart';

/// Row in the inspect tab: a value and what ends up on the clipboard when
/// copying.
class SpecRow {
  const SpecRow(
    this.term,
    this.detail,
    this.copy, {
    this.swatch,
    this.token,
    this.image,
    this.isText = false,
  });

  final String term;
  final String detail;
  final String copy;

  /// Color or gradient next to the value.
  final PaintSource? swatch;

  /// Name of the token behind the value.
  final String? token;

  /// ID of an image that fills the shape.
  final String? image;

  /// Text content that takes the whole width.
  final bool isText;
}

class SpecSection {
  const SpecSection(this.title, this.rows, {this.shorthand});

  final String title;
  final List<SpecRow> rows;

  /// The whole section as CSS.
  final String? shorthand;
}

/// Sections for [shapes], after `inspect/styles/panels` from Penpot. [tokenOf]
/// gives the token behind an attribute if it applies, [colorOf] the name of a
/// library color from the source of a fill or stroke and [variantOf] the
/// properties of a variant or a whole set.
List<SpecSection> styleSections(
  PenpotPage page,
  List<Shape> shapes, {
  required ColorFormat colors,
  required String Function(String mediaId) imageUrl,
  String? Function(Shape shape, String attribute)? tokenOf,
  String? Function(Json style)? typographyOf,
  String? Function(Json source, String prefix)? colorOf,
  List<(String, String)> Function(Shape shape)? variantOf,
}) {
  final css = CssWriter(
    page,
    imageUrl: imageUrl,
    colors: colors,
    ignoresSvg: true,
  );
  final single = shapes.length == 1;
  final writer = _Sections(
    css,
    colors,
    tokenOf ?? (_, _) => null,
    colorOf ?? (_, _) => null,
  );
  final variant = single
      ? variantOf?.call(shapes.first) ?? const <(String, String)>[]
      : const <(String, String)>[];
  SpecSection section(
    String title,
    List<SpecRow> Function(Shape shape) rows, {
    String? Function(Shape shape)? shorthand,
  }) => SpecSection(title, [
    for (final shape in shapes) ...rows(shape),
  ], shorthand: single ? shorthand?.call(shapes.first) : null);
  final all = [
    if (single) ...[
      if (variant.isEmpty)
        section(tr('Visibility'), writer.visibility)
      else
        SpecSection(tr('Variant Properties'), [
          for (final (name, value) in variant)
            SpecRow(name, value.isEmpty ? '--' : value, value),
        ]),
      section(
        tr('Size and position'),
        writer.geometry,
        shorthand: (shape) => css
            .valueOf(shape, 'border-radius')
            ?.let((value) => 'border-radius: $value;'),
      ),
    ],
    section(tr('Fill'), writer.fills, shorthand: writer.fillShorthand),
    section(tr('Stroke'), writer.strokes, shorthand: writer.strokeShorthand),
    section(
      tr('Text'),
      (shape) => writer.texts(shape, typographyOf),
      shorthand: (shape) => shape.type == ShapeType.text
          ? css
                .commonTextStyle(shape)
                .map((row) => '${row.$1}: ${row.$2};')
                .join('\n')
          : null,
    ),
    section(
      tr('Shadow'),
      writer.shadows,
      shorthand: (shape) => css
          .valueOf(shape, 'box-shadow')
          ?.let((value) => 'box-shadow: $value;'),
    ),
    section(tr('Blur effects'), writer.blur),
    if (single) ...[
      section('SVG', writer.svg),
      section(tr('Layout'), writer.layout, shorthand: writer.layoutShorthand),
    ],
    section(
      single && page[shapes.first.parentId]?.isGrid == true
          ? tr('Grid element')
          : single && page[shapes.first.parentId]?.isFlex == true
          ? tr('Flex element')
          : tr('Layout Element'),
      writer.layoutItem,
      shorthand: writer.itemShorthand,
    ),
  ];
  return [
    for (final section in all)
      if (section.rows.isNotEmpty) section,
  ];
}

class _Sections {
  _Sections(this.css, this.colors, this.tokenOf, this.colorOf);

  final CssWriter css;
  final ColorFormat colors;
  final String? Function(Shape shape, String attribute) tokenOf;
  final String? Function(Json source, String prefix) colorOf;

  /// `border-top-left-radius` → “Border Top Left Radius”.
  static String _term(String property) => property
      .split('-')
      .map((word) => '${word[0].toUpperCase()}${word.substring(1)}')
      .join(' ');

  SpecRow _row(Shape shape, String property, String value, [String? token]) {
    final name = token == null ? null : tokenOf(shape, token);
    return SpecRow(
      _term(property),
      value,
      name ?? '$property: $value;',
      token: name,
    );
  }

  /// Rows for all properties from [tokens] that the shape has. The value is the
  /// attribute that their token is attached to.
  List<SpecRow> _rows(Shape shape, Map<String, String?> tokens) => [
    for (final MapEntry(key: property, value: token) in tokens.entries)
      if (css.valueOf(shape, property) case final value?)
        _row(shape, property, value, token),
  ];

  // --- Sections -------------------------------------------------------------

  List<SpecRow> visibility(Shape shape) => [
    ..._rows(shape, const {'opacity': 'opacity', 'mix-blend-mode': null}),
    if (shape.hidden) _row(shape, 'visibility', 'hidden'),
    if (shape.clipsContent) _row(shape, 'overflow', 'hidden'),
  ];

  List<SpecRow> geometry(Shape shape) => [
    _row(shape, 'width', px(shape.selrect.width), 'width'),
    _row(shape, 'height', px(shape.selrect.height), 'height'),
    ..._rows(shape, const {'left': null, 'top': null}),
    if (shape.type == ShapeType.circle)
      _row(shape, 'border-radius', '50%')
    else if (shape.radii.every((r) => r == shape.radii.first))
      ..._rows(shape, const {'border-radius': 'r1'})
    else
      for (final (i, corner) in const [
        'top-left',
        'top-right',
        'bottom-right',
        'bottom-left',
      ].indexed)
        if (shape.radii[i] > 0)
          _row(shape, 'border-$corner-radius', px(shape.radii[i]), 'r${i + 1}'),
    ..._rows(shape, const {'transform': 'rotation'}),
  ];

  /// Color, gradient or image. [property] is the CSS property when copying.
  SpecRow? _paint(
    Shape shape,
    Json source,
    String prefix, {
    required String term,
    required String property,
    String? token,
  }) {
    final paint = PaintSource.parse(source, prefix);
    if (paint == null) return null;
    final value = css.paint(source, prefix, shape.selrect.size)!;
    final name = token == null ? null : tokenOf(shape, token);
    final color = paint.color;
    return SpecRow(
      term,
      colorOf(source, prefix) ??
          switch ((color, paint.gradient?.radial)) {
            (final color?, _) => _label(color),
            (_, null) => tr('Image'),
            (_, true) => tr('Radial gradient'),
            (_, false) => tr('Linear gradient'),
          },
      name ?? '$property: $value;',
      swatch: paint.image == null ? paint : null,
      token: name,
      image: paint.image?.id,
    );
  }

  String _label(Color color) => colors == ColorFormat.hex
      ? '${hexOf(color)} ${numberText(color.a * 100, digits: 0)}%'
      : cssColor(color, colors);

  /// Attributes from an imported file, those of a style one by one.
  List<SpecRow> svg(Shape shape) =>
      shape.type == ShapeType.frame || shape.type == ShapeType.text
      ? const []
      : [
          for (final MapEntry(:key, :value)
              in (asJson(shape.json['svgAttrs']) ?? const {}).entries)
            if (asJson(value) case final style?)
              for (final MapEntry(:key, :value) in style.entries)
                SpecRow(key, '$value', '$key: $value;')
            else
              SpecRow(key, '$value', '$key: $value;'),
        ];

  List<SpecRow> fills(Shape shape) => [
    if (shape.type != ShapeType.group && shape.type != ShapeType.text)
      for (final (i, fill) in shape.rawFills.indexed)
        ?_paint(
          shape,
          fill,
          'fill',
          term: 'Background',
          property: 'background',
          token: i == 0 ? 'fill' : null,
        ),
  ];

  String? fillShorthand(Shape shape) {
    final values = [
      if (shape.type != ShapeType.group && shape.type != ShapeType.text)
        for (final fill in shape.rawFills)
          ?css.paint(fill, 'fill', shape.selrect.size),
    ];
    if (values.isEmpty) return null;
    return 'background: ${cssLayers(values)};';
  }

  List<SpecRow> strokes(Shape shape) {
    final rows = <SpecRow>[];
    for (final (i, source) in shape.rawStrokes.indexed) {
      final stroke = StrokeSpec.parse(source, allowSides: shape.hasStrokeSides);
      if (stroke == null) continue;
      String? token(String name) => i == 0 ? name : null;
      final color = _paint(
        shape,
        source,
        'stroke',
        term: 'Border Color',
        property: stroke.source.gradient == null
            ? 'border-color'
            : 'border-image',
        token: token('strokeColor'),
      );
      if (color != null) rows.add(color);
      rows.add(_row(shape, 'border-style', stroke.style.name));
      if (stroke.sides case final sides?) {
        for (final (side, name) in const [
          'top',
          'right',
          'bottom',
          'left',
        ].indexed) {
          rows.add(
            _row(
              shape,
              'border-$name-width',
              px(sides[side]),
              token(StrokeSpec.sideKeys[side]),
            ),
          );
        }
      } else {
        rows.add(
          _row(
            shape,
            'border-width',
            px(stroke.width),
            token('strokeWidthTop'),
          ),
        );
      }
    }
    return rows;
  }

  String? strokeShorthand(Shape shape) {
    if (shape.strokes.isEmpty) return null;
    return [
      for (final property in const ['border', 'border-image', 'border-width'])
        if (css.valueOf(shape, property) case final value?)
          '$property: $value;',
    ].join('\n');
  }

  List<SpecRow> shadows(Shape shape) => [
    if (shape.shadows.isNotEmpty)
      if (tokenOf(shape, 'shadow') case final token?)
        SpecRow('Shadow', token, token, token: token),
    for (final shadow in shape.shadows) ...[
      SpecRow(
        'Shadow Color',
        _label(shadow.color),
        cssColor(shadow.color, colors),
        swatch: PaintSource(color: shadow.color),
      ),
      SpecRow(
        shadow.inner ? 'Inner Shadow' : 'Drop Shadow',
        [
          shadow.offset.dx,
          shadow.offset.dy,
          shadow.blur,
          shadow.spread,
        ].map(px).join(' '),
        'box-shadow: ${css.shadow(shadow)};',
      ),
    ],
  ];

  List<SpecRow> blur(Shape shape) => [
    if (shape.layerBlur > 0)
      _row(shape, 'filter', 'blur(${px(shape.layerBlur)})'),
    ..._rows(shape, const {'backdrop-filter': null}),
  ];

  List<SpecRow> layout(Shape shape) => shape.hasLayout
      ? _rows(shape, const {
          'display': null,
          'flex-direction': null,
          'flex-wrap': null,
          'grid-template-rows': null,
          'grid-template-columns': null,
          'align-items': null,
          'align-content': null,
          'justify-items': null,
          'justify-content': null,
          'row-gap': 'rowGap',
          'column-gap': 'columnGap',
          'gap': 'rowGap',
          'padding-block-start': 'p1',
          'padding-inline-end': 'p2',
          'padding-block-end': 'p3',
          'padding-inline-start': 'p4',
        })
      : const [];

  String? _joined(Shape shape, List<String> properties) {
    final rows = css.rowsOf(shape, properties);
    return rows.isEmpty
        ? null
        : rows.map((row) => '${row.$1}: ${row.$2};').join('\n');
  }

  String? layoutShorthand(Shape shape) => shape.hasLayout
      ? _joined(shape, const [
          'display',
          'flex-direction',
          'flex-wrap',
          'grid-template-rows',
          'grid-template-columns',
          'grid-auto-flow',
          'align-items',
          'align-content',
          'justify-items',
          'justify-content',
          'gap',
          'row-gap',
          'column-gap',
          'padding',
        ])
      : null;

  List<SpecRow> layoutItem(Shape shape) => _rows(shape, const {
    'margin-block-start': 'm1',
    'margin-inline-end': 'm2',
    'margin-block-end': 'm3',
    'margin-inline-start': 'm4',
    'max-height': 'layoutItemMaxH',
    'min-height': 'layoutItemMinH',
    'max-width': 'layoutItemMaxW',
    'min-width': 'layoutItemMinW',
    'align-self': null,
    'justify-self': null,
    'flex-shrink': null,
    'flex': null,
    'grid-column': null,
    'grid-row': null,
    'grid-area': null,
  });

  String? itemShorthand(Shape shape) => _joined(shape, const [
    'margin',
    'max-height',
    'min-height',
    'max-width',
    'min-width',
    'align-self',
    'justify-self',
    'flex-shrink',
    'flex',
    'grid-column',
    'grid-row',
    'grid-area',
  ]);

  // --- Text -----------------------------------------------------------------

  /// One block per style, equal ones next to each other combined.
  List<SpecRow> texts(Shape shape, String? Function(Json style)? typographyOf) {
    if (shape.type != ShapeType.text) return const [];
    final rows = <SpecRow>[];
    final sources = [
      for (final set in asJsonList(asJson(shape.json['content'])?['children']))
        ...asJsonList(set['children']),
    ];
    List<SpecRow>? last;
    final text = StringBuffer();
    void flush() {
      if (last == null) return;
      final content = '$text'.trim();
      rows
        ..addAll(last!)
        ..add(SpecRow(tr('Text'), content, content, isText: true));
      last = null;
      text.clear();
    }

    for (final (i, paragraph) in shape.text.paragraphs.indexed) {
      final leaves = asJsonList(sources[i]['children']);
      if (last != null) text.write('\n');
      for (final (j, span) in paragraph.spans.indexed) {
        if (span.text.trim().isEmpty) {
          text.write(span.text);
          continue;
        }
        final style = {...sources[i], ...leaves[j]};
        final now = _style(shape, paragraph, span, style, typographyOf);
        if (last == null || !_same(last!, now)) {
          flush();
          last = now;
        }
        text.write(span.text);
      }
    }
    flush();
    return rows;
  }

  static bool _same(List<SpecRow> a, List<SpecRow> b) =>
      a.length == b.length &&
      a.indexed.every(
        (entry) =>
            entry.$2.copy == b[entry.$1].copy &&
            entry.$2.term == b[entry.$1].term,
      );

  List<SpecRow> _style(
    Shape shape,
    TextParagraph paragraph,
    TextSpanData span,
    Json style,
    String? Function(Json style)? typographyOf,
  ) {
    final composite = tokenOf(shape, 'typography');
    final name = composite ?? typographyOf?.call(style);
    final rows = css.textStyle(span, shape.selrect.size);
    const tokens = {
      'font-family': 'fontFamily',
      'font-size': 'fontSize',
      'font-weight': 'fontWeight',
      'line-height': 'lineHeight',
      'letter-spacing': 'letterSpacing',
      'text-decoration': 'textDecoration',
    };
    final transform = style['textTransform'];
    return [
      for (final fill in asJsonList(style['fills']))
        ?_paint(
          shape,
          fill,
          'fill',
          term: 'Font Color',
          property: fill['fillColor'] == null ? 'background' : 'color',
          token: 'fill',
        ),
      if (name != null) SpecRow('Typography', name, name, token: composite),
      for (final (property, value) in rows)
        if (tokens.containsKey(property))
          SpecRow(
            _term(property),
            property == 'font-family'
                ? span.fontId == 'sourcesanspro'
                      ? 'Source Sans Pro'
                      : span.fontFamily
                : value,
            tokenOf(shape, tokens[property]!) ?? '$property: $value;',
            token: tokenOf(shape, tokens[property]!),
          )
        else if (property == 'font-style')
          _row(shape, property, value),
      if (transform is String && transform != 'none' && transform.isNotEmpty)
        _row(shape, 'text-transform', transform, 'textCase'),
      if (paragraph.align != 'left') _row(shape, 'text-align', paragraph.align),
      if (paragraph.isListItem) _row(shape, 'list-style-type', 'disc'),
    ];
  }
}
