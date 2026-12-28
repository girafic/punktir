import 'dart:math' as math;
import 'dart:ui';

import '../editor/grid_cells.dart';
import '../editor/grid_layout.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/matrix2d.dart';
import '../model/paint_source.dart';
import '../model/shape.dart';
import '../model/text_content.dart';
import '../render/shape_painter.dart';
import 'css_values.dart';
import 'web_fonts.dart';

typedef CssRow = (String property, String value);

/// Properties of a shape as CSS, after `code_gen/style_css*.cljs` from Penpot.
/// What CSS cannot express, see [needsSvg], becomes embedded SVG in the HTML
/// version.
class CssWriter {
  CssWriter(
    this.page, {
    required this.imageUrl,
    this.colors = ColorFormat.hex,
    this.ignoresSvg = false,
    Iterable<Shape> roots = const [],
  }) : _roots = {for (final shape in roots) shape.id};

  final PenpotPage page;
  final String Function(String mediaId) imageUrl;
  final ColorFormat colors;

  /// Also describes what is in the code as SVG, for example the stroke of a
  /// path.
  final bool ignoresSvg;

  /// Shapes that the code starts with. They are in the flow of the page and not
  /// at their place on the canvas.
  final Set<String> _roots;

  /// Order in the code.
  static const List<String> properties = [
    'position',
    'left',
    'top',
    'width',
    'height',
    'transform',
    'background',
    'border',
    'border-image',
    'border-width',
    'border-radius',
    'box-shadow',
    'filter',
    'backdrop-filter',
    'opacity',
    'mix-blend-mode',
    'overflow',
    'display',
    'flex-direction',
    'flex-wrap',
    'grid-template-rows',
    'grid-template-columns',
    'grid-template-areas',
    'grid-auto-flow',
    'align-items',
    'align-content',
    'justify-items',
    'justify-content',
    'gap',
    'row-gap',
    'column-gap',
    'padding',
    'flex',
    'flex-shrink',
    'margin',
    'max-height',
    'min-height',
    'max-width',
    'min-width',
    'align-self',
    'justify-self',
    'grid-column',
    'grid-row',
    'grid-area',
    'z-index',
  ];

  /// For rotated children of a layout, a second element carries these.
  static const Set<String> _outside = {
    'position',
    'left',
    'top',
    'flex',
    'flex-shrink',
    'margin',
    'max-height',
    'min-height',
    'max-width',
    'min-width',
    'align-self',
    'justify-self',
    'grid-column',
    'grid-row',
    'grid-area',
    'z-index',
  };

  // --- Classification -------------------------------------------------------

  Shape? _parent(Shape shape) => page[shape.parentId];
  bool _isRoot(Shape shape) => _roots.contains(shape.id);
  bool _inLayout(Shape shape) =>
      !_isRoot(shape) && (_parent(shape)?.hasLayout ?? false);
  bool _inFlow(Shape shape) => _inLayout(shape) && !shape.isAbsolute;
  bool _inFlex(Shape shape) => _inFlow(shape) && _parent(shape)!.isFlex;
  bool _inGrid(Shape shape) => _inFlow(shape) && _parent(shape)!.isGrid;

  /// Whether a shape only looks as designed when it is SVG, `svg-markup?`.
  static bool needsSvg(Shape shape) {
    final strokes = shape.strokes;
    final stroke = strokes.firstOrNull;
    return shape.isPathLike ||
        shape.type == ShapeType.svgRaw ||
        shape.isMaskedGroup ||
        shape.svgMask != null ||
        shape.fills.any((fill) => fill.svg != null) ||
        strokes.any((stroke) => stroke.source.svg != null) ||
        shape.type == ShapeType.text &&
            (shape.shadows.isNotEmpty || strokes.isNotEmpty) ||
        shape.fills.length > 1 ||
        strokes.length > 1 ||
        stroke != null &&
            (stroke.alignment != StrokeAlignment.inner ||
                stroke.style == StrokeStyle.mixed ||
                stroke.source.gradient != null &&
                    (shape.type == ShapeType.circle ||
                        shape.hasRadius ||
                        stroke.style != StrokeStyle.solid));
  }

  /// Children of a layout that are rotated need an element around them that
  /// keeps their place free.
  bool hasWrapper(Shape shape) => _inFlow(shape) && !shape.transform.isIdentity;

  // --- Single values --------------------------------------------------------

  String? valueOf(Shape shape, String property) {
    final json = shape.json;
    final svg = !ignoresSvg && needsSvg(shape);
    String? size(String key) =>
        _inLayout(shape) ? _px(asDouble(json[key])) : null;
    return switch (property) {
      'position' => _position(shape, svg),
      'left' => _place(shape)?.dx.let(px),
      'top' => _place(shape)?.dy.let(px),
      'width' => _width(shape),
      'height' => _height(shape),
      'transform' => _transform(shape, svg),
      'background' =>
        svg || shape.type == ShapeType.group ? null : _background(shape),
      'border' => svg ? null : _border(shape),
      'border-image' => svg ? null : _borderImage(shape),
      'border-width' => svg ? null : _sideWidths(shape),
      'border-radius' => svg ? null : _radius(shape),
      'box-shadow' =>
        svg || shape.type == ShapeType.group ? null : _shadows(shape),
      'filter' => svg ? null : _filter(shape),
      'backdrop-filter' =>
        svg
            ? null
            : shape.backgroundBlur > 0
            ? 'blur(${px(shape.backgroundBlur)})'
            : null,
      'opacity' => shape.opacity < 1 ? numberText(shape.opacity) : null,
      'mix-blend-mode' =>
        shape.blendMode == BlendMode.srcOver ? null : '${json['blendMode']}',
      'overflow' => shape.clipsContent && !svg ? 'hidden' : null,
      'display' =>
        shape.hidden
            ? 'none'
            : shape.isFlex
            ? 'flex'
            : shape.isGrid
            ? 'grid'
            : null,
      'flex-direction' => shape.isFlex ? _text(json['layoutFlexDir']) : null,
      'flex-wrap' => shape.isFlex ? _text(json['layoutWrapType']) : null,
      'align-items' => shape.hasLayout ? _text(json['layoutAlignItems']) : null,
      'align-content' =>
        shape.hasLayout ? _text(json['layoutAlignContent']) : null,
      'justify-items' =>
        shape.isGrid ? _text(json['layoutJustifyItems']) : null,
      'justify-content' =>
        shape.hasLayout ? _text(json['layoutJustifyContent']) : null,
      'grid-template-rows' =>
        shape.isGrid ? _tracks(json['layoutGridRows']) : null,
      'grid-template-columns' =>
        shape.isGrid ? _tracks(json['layoutGridColumns']) : null,
      'grid-template-areas' => shape.isGrid ? _areas(shape) : null,
      'grid-auto-flow' =>
        shape.isGrid && json['layoutGridDir'] == 'column' ? 'column' : null,
      'gap' || 'row-gap' || 'column-gap' => _gap(shape, property),
      'padding' => _sides(shape, padding: true)?.let(_shorthand),
      'padding-block-start' => _side(shape, 0, padding: true),
      'padding-inline-end' => _side(shape, 1, padding: true),
      'padding-block-end' => _side(shape, 2, padding: true),
      'padding-inline-start' => _side(shape, 3, padding: true),
      'margin' => _sides(shape, padding: false)?.let(_shorthand),
      'margin-block-start' => _side(shape, 0, padding: false),
      'margin-inline-end' => _side(shape, 1, padding: false),
      'margin-block-end' => _side(shape, 2, padding: false),
      'margin-inline-start' => _side(shape, 3, padding: false),
      'flex' => _fillsMainAxis(shape) ? '1' : null,
      'flex-shrink' =>
        _inFlex(shape) &&
                !_fillsMainAxis(shape) &&
                json['layoutItemHSizing'] != 'auto' &&
                json['layoutItemVSizing'] != 'auto'
            ? '0'
            : null,
      'max-width' => size('layoutItemMaxW'),
      'max-height' => size('layoutItemMaxH'),
      'min-width' =>
        size('layoutItemMinW') ?? _hugged(shape, 'layoutItemHSizing', svg),
      'min-height' =>
        size('layoutItemMinH') ?? _hugged(shape, 'layoutItemVSizing', svg),
      'align-self' => _self(shape, 'alignSelf', 'layoutItemVSizing'),
      'justify-self' => _self(shape, 'justifySelf', 'layoutItemHSizing'),
      'grid-column' => _cell(shape, isRow: false),
      'grid-row' => _cell(shape, isRow: true),
      'grid-area' => _areaOf(shape),
      'z-index' =>
        _inLayout(shape) && doubleOr(json['layoutItemZIndex'], 0) != 0
            ? '${json['layoutItemZIndex']}'
            : null,
      _ => null,
    };
  }

  static String? _text(Object? value) => value is String ? value : null;
  static String? _px(double? value) => value == null ? null : px(value);

  static String _length(double value) => value == 0 ? '0' : px(value);

  static String _shorthand(List<double> sides) {
    final [top, right, bottom, left] = [
      for (final side in sides) _length(side),
    ];
    return switch ((top == bottom, right == left)) {
      (true, true) when top == right => top,
      (true, true) => '$top $right',
      (_, true) => '$top $right $bottom',
      _ => '$top $right $bottom $left',
    };
  }

  String? _position(Shape shape, bool svg) {
    if (_isRoot(shape)) return 'relative';
    if (!_inFlow(shape)) return 'absolute';
    return shape.isContainer || svg ? 'relative' : null;
  }

  /// Position in the parent. CSS counts from the inner edge of the border,
  /// Penpot from the outer one.
  Offset? _place(Shape shape) {
    final parent = _parent(shape);
    if (parent == null || _isRoot(shape) || _inFlow(shape)) return null;
    final center = parent.inverseMatrix.apply(shape.selrect.center);
    final size = shape.selrect.size;
    final corner = center - Offset(size.width / 2, size.height / 2);
    final stroke = needsSvg(parent) ? null : parent.strokes.firstOrNull;
    final sides = stroke?.sides;
    return corner -
        (parent.isRoot ? Offset.zero : parent.selrect.topLeft) -
        Offset(
          sides?[3] ?? stroke?.width ?? 0,
          sides?[0] ?? stroke?.width ?? 0,
        );
  }

  static bool _isRow(Shape board) =>
      !'${board.json['layoutFlexDir']}'.startsWith('column');

  bool _fillsMainAxis(Shape shape) =>
      _inFlex(shape) &&
      shape.json[_isRow(_parent(shape)!)
              ? 'layoutItemHSizing'
              : 'layoutItemVSizing'] ==
          'fill';

  String? _width(Shape shape) {
    if (shape.type == ShapeType.text &&
        shape.json['growType'] == 'auto-width') {
      return null;
    }
    return _size(
      shape,
      'layoutItemHSizing',
      shape.selrect.width,
      across: false,
    );
  }

  String? _height(Shape shape) {
    if (shape.type == ShapeType.text &&
        shape.json['growType'] == 'auto-height') {
      return null;
    }
    return _size(
      shape,
      'layoutItemVSizing',
      shape.selrect.height,
      across: true,
    );
  }

  String? _size(Shape shape, String key, double value, {required bool across}) {
    final sizing = shape.json[key];
    if (sizing == 'fill' && _inFlow(shape)) {
      // Across the direction of a flex layout, only a percentage fills. In a
      // grid, children stretch by themselves.
      return _inFlex(shape) && _isRow(_parent(shape)!) == across
          ? '100%'
          : null;
    }
    if (sizing == 'auto' && shape.hasLayout && !needsSvg(shape)) {
      return across ? 'auto' : 'fit-content';
    }
    return px(value);
  }

  /// Boards that follow their content and clip at the edge should not drop
  /// below their size in the design.
  String? _hugged(Shape shape, String key, bool svg) =>
      shape.json[key] == 'auto' && shape.clipsContent && shape.hasLayout && !svg
      ? px(
          key == 'layoutItemHSizing'
              ? shape.selrect.width
              : shape.selrect.height,
        )
      : null;

  String? _transform(Shape shape, bool svg) {
    final parent = _parent(shape);
    final own = svg ? Matrix2D.identity : shape.transform;
    final around = parent == null || _isRoot(shape)
        ? Matrix2D.identity
        : parent.transform.inverted();
    final total = around.multiply(own);
    final turned = total.isIdentity ? null : _matrix(total);
    return hasWrapper(shape)
        ? ['translate(-50%, -50%)', ?turned].join(' ')
        : turned;
  }

  static String _matrix(Matrix2D m) {
    final isTurn =
        (m.a - m.d).abs() < 1e-4 &&
        (m.b + m.c).abs() < 1e-4 &&
        (m.a * m.a + m.b * m.b - 1).abs() < 1e-3;
    if (isTurn) {
      final degrees = math.atan2(m.b, m.a) * 180 / math.pi % 360;
      return 'rotate(${numberText(degrees, digits: 2)}deg)';
    }
    return 'matrix(${[
      for (final v in [m.a, m.b, m.c, m.d]) numberText(v),
      '0',
      '0',
    ].join(', ')})';
  }

  // --- Appearance -----------------------------------------------------------

  /// Color, gradient or image from the file. [prefix] is `fill` or `stroke`.
  String? paint(Json source, String prefix, Size size) {
    final parsed = PaintSource.parse(source, prefix);
    if (parsed == null) return null;
    if (parsed.color case final color?) return cssColor(color, colors);
    if (parsed.gradient != null) {
      return cssGradient(
        source['${prefix}ColorGradient'],
        size,
        colors,
        opacity: parsed.opacity,
      );
    }
    final url =
        'url("${imageUrl(parsed.image!.id)}") '
        '${_imagePlace(parsed.image!, size)} no-repeat';
    if (parsed.opacity == 1) return url;
    // CSS has no opacity for a background image. A white layer comes closest to
    // it, as in Penpot.
    final veil = cssColor(
      Color.fromRGBO(255, 255, 255, 1 - parsed.opacity),
      colors,
    );
    return 'linear-gradient($veil, $veil), $url';
  }

  /// Position and size of an image in an area of [size].
  static String _imagePlace(ImageRef image, Size size) {
    final keeps = image.keepAspectRatio && image.size != null;
    if (image.crop == null || size.isEmpty) {
      return 'center / ${image.keepAspectRatio ? 'cover' : '100% 100%'}';
    }
    final box = Offset.zero & size;
    final target = image.targetIn(box);
    final rect = keeps ? ImageRef.cover(target, image.size!) : target;
    String percent(double value) => '${numberText(value * 100)}%';
    // Percentages of the position refer to the space that remains beside the
    // image.
    String place(double offset, double room) =>
        room.abs() < 1e-6 ? '0%' : percent(offset / room);
    return '${place(rect.left, size.width - rect.width)} '
        '${place(rect.top, size.height - rect.height)} / '
        '${percent(rect.width / size.width)} '
        '${percent(rect.height / size.height)}';
  }

  String? _background(Shape shape) {
    if (shape.rawFills.length > 1) return null;
    final fill =
        shape.rawFills.firstOrNull ??
        (shape.type == ShapeType.image
            ? {'fillImage': shape.json['metadata']}
            : null);
    return fill == null ? null : paint(fill, 'fill', shape.selrect.size);
  }

  static Json? _strokeOf(Shape shape) => shape.rawStrokes
      .where((s) => StrokeSpec.parse(s, allowSides: true) != null)
      .firstOrNull;

  String? _border(Shape shape) {
    final stroke = shape.strokes.firstOrNull;
    if (stroke == null) return null;
    final color = stroke.source.color;
    return '${px(stroke.width)} ${stroke.style.name} '
        '${color == null ? 'transparent' : cssColor(color, colors)}';
  }

  String? _borderImage(Shape shape) =>
      shape.strokes.firstOrNull?.source.gradient == null
      ? null
      : '${paint(_strokeOf(shape)!, 'stroke', shape.selrect.size)} 1';

  String? _sideWidths(Shape shape) =>
      shape.strokes.firstOrNull?.sides?.let(_shorthand);

  String? _radius(Shape shape) {
    if (shape.type == ShapeType.circle) return '50%';
    if (!shape.hasRadius || shape.type == ShapeType.text) return null;
    final [r1, r2, r3, r4] = [for (final r in shape.radii) _length(r)];
    return r1 == r2 && r2 == r3 && r3 == r4 ? r1 : '$r1 $r2 $r3 $r4';
  }

  /// A shadow in the notation of `box-shadow`.
  String shadow(ShadowSpec shadow) => [
    if (shadow.inner) 'inset',
    _length(shadow.offset.dx),
    _length(shadow.offset.dy),
    _length(shadow.blur),
    _length(shadow.spread),
    cssColor(shadow.color, colors),
  ].join(' ');

  String? _shadows(Shape shape) =>
      shape.shadows.isEmpty ? null : shape.shadows.map(shadow).join(', ');

  /// Groups have no box that could cast a shadow.
  String? _filter(Shape shape) {
    final parts = [
      if (shape.type == ShapeType.group)
        for (final s in shape.shadows)
          if (!s.inner)
            'drop-shadow(${px(s.offset.dx)} ${px(s.offset.dy)} '
                '${px(s.blur / 2)} ${cssColor(s.color, colors)})',
      if (shape.layerBlur > 0) 'blur(${px(shape.layerBlur)})',
    ];
    return parts.isEmpty ? null : parts.join(' ');
  }

  // --- Layout ---------------------------------------------------------------

  String? _gap(Shape shape, String property) {
    if (!shape.hasLayout) return null;
    final gap = asJson(shape.json['layoutGap']);
    final row = doubleOr(gap?['rowGap'], 0);
    final column = doubleOr(gap?['columnGap'], 0);
    if (row == column) return property == 'gap' && row != 0 ? px(row) : null;
    return switch (property) {
      'row-gap' when row != 0 => px(row),
      'column-gap' when column != 0 => px(column),
      _ => null,
    };
  }

  /// Top, right, bottom, left. `null` if all are 0.
  List<double>? _sides(Shape shape, {required bool padding}) {
    if (padding ? !shape.hasLayout : !_inFlow(shape)) return null;
    final json = asJson(
      shape.json[padding ? 'layoutPadding' : 'layoutItemMargin'],
    );
    final sides = [
      for (var i = 1; i <= 4; i++)
        doubleOr(json?['${padding ? 'p' : 'm'}$i'], 0),
    ];
    return sides.every((side) => side == 0) ? null : sides;
  }

  String? _side(Shape shape, int index, {required bool padding}) {
    final side = _sides(shape, padding: padding)?[index] ?? 0;
    return side == 0 ? null : px(side);
  }

  static String? _tracks(Object? source) {
    final tracks = asJsonList(source);
    if (tracks.isEmpty) return null;
    return [
      for (final track in tracks)
        switch (track['type']) {
          'flex' => '${numberText(doubleOr(track['value'], 1), digits: 2)}fr',
          'percent' => '${numberText(doubleOr(track['value'], 0), digits: 2)}%',
          'auto' => 'auto',
          _ => px(doubleOr(track['value'], 0)),
        },
    ].join(' ');
  }

  static String? _areaName(GridCell? cell) =>
      cell?.areaName?.replaceAll(' ', '-');

  static String? _areas(Shape shape) {
    final plan = GridPlan(shape);
    if (!plan.cells.values.any((cell) => _areaName(cell) != null)) return null;
    return [
      for (var row = 1; row <= plan.rows.length; row++)
        '"${[for (var column = 1; column <= plan.columns.length; column++) _areaName(plan.cellAt(row, column)) ?? '.'].join(' ')}"',
    ].join(' ');
  }

  GridCell? _cellOf(Shape shape) =>
      _inGrid(shape) ? GridPlan(_parent(shape)!).cellOf(shape.id) : null;

  String? _areaOf(Shape shape) => _areaName(_cellOf(shape));

  String? _cell(Shape shape, {required bool isRow}) {
    final cell = _cellOf(shape);
    if (cell == null || _areaName(cell) != null) return null;
    if (cell.position != 'manual' && cell.isSingle) return null;
    final from = isRow ? cell.row : cell.column;
    final span = isRow ? cell.rowSpan : cell.columnSpan;
    return span > 1 ? '$from / ${from + span}' : '$from';
  }

  String? _self(Shape shape, String key, String sizing) {
    if (_inFlex(shape)) {
      return key == 'alignSelf'
          ? _text(shape.json['layoutItemAlignSelf'])
          : null;
    }
    final cell = _cellOf(shape);
    if (cell == null) return null;
    final own = _text(cell.json[key]);
    if (own != null && own != 'auto') return own;
    return shape.json[sizing] == 'fill' ? 'stretch' : null;
  }

  // --- Text -----------------------------------------------------------------

  /// Font and color of a span.
  List<CssRow> textStyle(TextSpanData span, Size size, {Json? source}) {
    final fill = span.fills.firstOrNull;
    final sources = asJsonList(source?['fills']);
    // A color is enough as `color`. Everything else becomes the background that
    // the letters cut out.
    final layers = fill?.color != null && span.fills.length == 1
        ? const <String>[]
        : [
            for (final entry in sources)
              if (PaintSource.parse(entry, 'fill')?.image == null)
                ?paint(entry, 'fill', size),
          ];
    return [
      ('font-family', cssFontFamily(span.fontId, span.fontFamily)),
      ('font-size', px(span.fontSize)),
      ('font-weight', '${span.fontWeight}'),
      if (span.italic) ('font-style', 'italic'),
      ('line-height', numberText(span.lineHeight)),
      if (span.letterSpacing != 0) ('letter-spacing', px(span.letterSpacing)),
      if (span.decoration != 'none') ('text-decoration', span.decoration),
      if (layers.isEmpty)
        if (fill?.color case final color?) ('color', cssColor(color, colors)),
      if (layers.isNotEmpty) ...[
        ('background', cssLayers(layers)),
        ('background-clip', 'text'),
        ('color', 'transparent'),
      ],
    ];
  }

  // --- Rules ----------------------------------------------------------------

  /// Name of a class from the beginning of the name and the identifier.
  static String selectorOf(Shape shape) {
    final name = shape.name
        .replaceAllMapped(
          RegExp('[äöüßÄÖÜ]'),
          (m) => const {
            'ä': 'ae',
            'ö': 'oe',
            'ü': 'ue',
            'ß': 'ss',
            'Ä': 'ae',
            'Ö': 'oe',
            'Ü': 'ue',
          }[m[0]]!,
        )
        .toLowerCase()
        .replaceAll(RegExp('[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+'), '');
    final start = name.substring(0, math.min(16, name.length));
    final tail = shape.id.substring(math.max(0, shape.id.length - 12));
    return [
      if (start.isEmpty || start.startsWith(RegExp('[0-9]'))) 'c',
      if (start.isNotEmpty) start.replaceAll(RegExp(r'-+$'), ''),
      tail,
    ].join('-');
  }

  static String _rule(String selector, Iterable<CssRow> rows) => [
    '$selector {',
    for (final (property, value) in rows) '  $property: $value;',
    '}',
  ].join('\n');

  /// Not in the code because it applies anyway.
  static const Map<String, String> _defaults = {
    'flex-direction': 'row',
    'flex-wrap': 'nowrap',
    'align-content': 'stretch',
    'justify-content': 'start',
  };

  List<CssRow> rowsOf(Shape shape, Iterable<String> properties) => [
    for (final property in properties)
      if (valueOf(shape, property) case final value?
          when _defaults[property] != value)
        (property, value),
  ];

  /// All rules for a shape, without its children.
  String rulesFor(Shape shape) {
    final selector = '.${selectorOf(shape)}';
    final wrapped = hasWrapper(shape);
    final svg = needsSvg(shape);
    final rules = <String>['/* ${shape.name.replaceAll('*/', '')} */'];
    if (wrapped) {
      final box = _boxInParent(shape);
      rules
        ..add(
          _rule('$selector-wrapper', [
            ...rowsOf(
              shape,
              properties.where(_outside.contains),
            ).where((row) => row.$1 != 'position'),
            ('position', 'relative'),
            ('width', px(box.width)),
            ('height', px(box.height)),
          ]),
        )
        ..add(
          _rule('$selector-wrapper > *', const [
            ('position', 'absolute'),
            ('left', '50%'),
            ('top', '50%'),
          ]),
        );
    }
    if (svg) {
      final shift =
          ShapePainter.boundsForExport(page, shape).topLeft -
          shape.selrect.topLeft;
      rules.add(
        _rule('$selector > svg', [
          ('position', 'absolute'),
          ('left', '0'),
          ('top', '0'),
          ('overflow', 'visible'),
          if (shift != Offset.zero)
            ('transform', 'translate(${px(shift.dx)}, ${px(shift.dy)})'),
        ]),
      );
    }
    final isText = shape.type == ShapeType.text && !svg;
    rules.add(
      _rule(selector, [
        ...rowsOf(
          shape,
          wrapped
              ? properties.where((property) => !_outside.contains(property))
              : properties,
        ),
        if (isText) ..._textBox(shape),
      ]),
    );
    if (isText) rules.addAll(_textRules(shape, selector));
    return rules.join('\n');
  }

  Size _boxInParent(Shape shape) {
    final inverse = _parent(shape)!.inverseMatrix;
    return Shape.boundsOf(shape.points.map(inverse.apply)).size;
  }

  /// What applies to the whole text.
  List<CssRow> _textBox(Shape shape) {
    final text = shape.text;
    final common = commonTextStyle(shape);
    final aligns = {for (final p in text.paragraphs) p.align};
    return [
      if (text.verticalAlign != 'top') ...[
        ('display', 'flex'),
        ('flex-direction', 'column'),
        (
          'justify-content',
          text.verticalAlign == 'center' ? 'center' : 'flex-end',
        ),
      ],
      (
        'white-space',
        shape.json['growType'] == 'auto-width' ? 'pre' : 'pre-wrap',
      ),
      if (aligns.length == 1 && aligns.single != 'left')
        ('text-align', aligns.single),
      if (text.paragraphs.isNotEmpty &&
          text.paragraphs.every((p) => p.isListItem))
        ('list-style-type', 'disc'),
      ...common,
    ];
  }

  Iterable<(int, TextParagraph, Json)> _paragraphs(Shape shape) sync* {
    var index = 0;
    for (final set in asJsonList(asJson(shape.json['content'])?['children'])) {
      for (final json in asJsonList(set['children'])) {
        yield (index, shape.text.paragraphs[index], json);
        index++;
      }
    }
  }

  /// Font values that are the same in every span.
  List<CssRow> commonTextStyle(Shape shape) {
    final styles = _spanStyles(shape).values.toList();
    if (styles.isEmpty) return const [];
    // A gradient belongs to the span, otherwise it would run across the whole
    // field.
    return [
      for (final row in styles.first)
        if (styles.every((style) => style.contains(row))) row,
    ];
  }

  Map<String, List<CssRow>> _spanStyles(Shape shape) => {
    for (final (index, paragraph, json) in _paragraphs(shape))
      for (final (i, span) in paragraph.spans.indexed)
        '$index-$i': textStyle(
          span,
          shape.selrect.size,
          source: asJsonList(json['children'])[i],
        ),
  };

  /// Spans and paragraphs that deviate.
  Iterable<String> _textRules(Shape shape, String selector) sync* {
    final common = commonTextStyle(shape);
    final aligns = {for (final p in shape.text.paragraphs) p.align};
    for (final (index, paragraph, _) in _paragraphs(shape)) {
      final rows = [
        if (aligns.length > 1) ('text-align', paragraph.align),
        if (paragraph.rtl) ('direction', 'rtl'),
      ];
      if (rows.isNotEmpty) yield _rule('$selector .p${index + 1}', rows);
    }
    for (final MapEntry(:key, :value) in _spanStyles(shape).entries) {
      final rows = [
        for (final row in value)
          if (!common.contains(row)) row,
      ];
      if (rows.isNotEmpty) yield _rule('$selector .t$key', rows);
    }
  }

  /// Whether a span needs a class of its own.
  Set<String> classesIn(Shape shape) => {
    for (final rule in _textRules(shape, ''))
      rule.substring(2, rule.indexOf(' {')),
  };

  static const String _prelude = '''
* {
  box-sizing: border-box;
}

body {
  margin: 0;
}

p, ul {
  margin: 0;
  padding: 0;
}''';

  /// Rules for [roots] and, with [nested], for everything inside too.
  static String sheet(
    PenpotPage page,
    List<Shape> roots, {
    required String Function(String mediaId) imageUrl,
    bool nested = true,
    bool prelude = true,
    ColorFormat colors = ColorFormat.hex,
  }) {
    final css = CssWriter(
      page,
      imageUrl: imageUrl,
      colors: colors,
      roots: roots,
    );
    final rules = <String>[];
    void visit(Shape shape) {
      rules.add(css.rulesFor(shape));
      // The content of an SVG needs no rules.
      if (!nested || needsSvg(shape)) return;
      for (final id in shape.children) {
        if (page[id] case final child? when !child.hidden) visit(child);
      }
    }

    roots.forEach(visit);
    final fonts = googleFontsUrl(visibleIn(page, roots));
    return [
      if (prelude && fonts != null) '@import url("$fonts");',
      if (prelude) _prelude,
      ...rules,
    ].join('\n\n');
  }
}

extension Let<T extends Object> on T {
  R let<R>(R Function(T value) f) => f(this);
}
