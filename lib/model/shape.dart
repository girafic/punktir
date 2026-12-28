import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../format/svg_document.dart';
import '../format/svg_nodes.dart';
import '../format/zip_file.dart';
import 'matrix2d.dart';
import 'paint_source.dart';
import 'path_data.dart';
import 'svg_paint.dart';
import 'text_content.dart';

enum ShapeType {
  frame,
  group,
  boolean,
  rect,
  path,
  text,
  circle,
  svgRaw,
  image,
}

/// A shape based on its raw JSON map.
///
/// The map remains the source of truth. Attributes that this editor does not
/// know survive every change that way. Instances are immutable; derived values
/// are only calculated when needed.
class Shape {
  Shape(
    Json json, {
    this.isOriginal = false,
    this.isArranged = false,
    this.entry,
  }) : _json = json,
       _form = null,
       _shift = Offset.zero;

  /// [form] in another place.
  Shape._moved(Shape form, this._shift, {required this.isArranged})
    : _form = form,
      isOriginal = false,
      entry = null;

  /// Moved shapes only get one when somebody asks for it.
  Json get json => _json ??= _form!._shiftedBy(_shift);
  Json? _json;

  final Shape? _form;
  final Offset _shift;

  /// The shape before it was moved. Shapes with the same one only differ in
  /// where they are.
  Shape get form => _form ?? this;

  /// Everything that does not depend on the place is the same there.
  Json get _look => form.json;

  /// How far it has been moved compared to [old], `null` if something else is
  /// different too.
  Offset? movedSince(Shape old) =>
      identical(form, old.form) ? _shift - old._shift : null;

  /// Unchanged from the file. When saving, such shapes are taken over byte for
  /// byte instead of being encoded again.
  final bool isOriginal;

  /// Where an unchanged shape is in the file, `null` if it was missing there.
  final ZipItem? entry;

  /// Copy whose content already lies as in the original. Recalculating a layout
  /// in it would be wrong: if a font is missing, the text would turn out
  /// differently.
  final bool isArranged;

  Shape get arranged => switch (_form) {
    final form? => Shape._moved(form, _shift, isArranged: true),
    null => Shape(json, isArranged: true),
  };

  late final String id = _form?.id ?? json['id'] as String;
  late final String parentId =
      _form?.parentId ?? json['parentId'] as String? ?? kRootId;
  late final String name = _form?.name ?? json['name'] as String? ?? '';

  late final ShapeType type = switch (_look['type']) {
    'frame' => ShapeType.frame,
    'group' => ShapeType.group,
    'bool' => ShapeType.boolean,
    'path' => ShapeType.path,
    'text' => ShapeType.text,
    'circle' => ShapeType.circle,
    'svg-raw' => ShapeType.svgRaw,
    'image' => ShapeType.image,
    _ => ShapeType.rect,
  };

  /// Children from bottom to top: index 0 is at the very back.
  late final List<String> children =
      _form?.children ?? asStringList(json['shapes']);

  bool get isRoot => id == kRootId;
  bool get isContainer =>
      type == ShapeType.frame ||
      type == ShapeType.group ||
      type == ShapeType.boolean;
  bool get isPathLike => type == ShapeType.path || type == ShapeType.boolean;

  // --- Geometry -----------------------------------------------------------

  /// Rectangle before applying [transform].
  late final Rect selrect = _form?.selrect.shift(_shift) ?? _parseSelrect();

  Rect _parseSelrect() {
    final r = asJson(json['selrect']) ?? json;
    return Rect.fromLTWH(
      doubleOr(r['x'], 0),
      doubleOr(r['y'], 0),
      doubleOr(r['width'], 0),
      doubleOr(r['height'], 0),
    );
  }

  late final Matrix2D transform =
      _form?.transform ?? Matrix2D.fromJson(json['transform']);

  /// Local coordinates → page.
  late final Matrix2D matrix = transform.isIdentity
      ? Matrix2D.identity
      : transform.around(selrect.center);

  late final Matrix2D inverseMatrix = matrix.isIdentity
      ? matrix
      : matrix.inverted();

  /// The four transformed corners.
  late final List<Offset> points = _parsePoints();

  List<Offset> _parsePoints() {
    if (_form case final form?) {
      return [for (final p in form.points) p + _shift];
    }
    final list = [
      for (final p in asJsonList(json['points']))
        Offset(doubleOr(p['x'], 0), doubleOr(p['y'], 0)),
    ];
    return list.length == 4 ? list : cornersOf(selrect, matrix);
  }

  static List<Offset> cornersOf(Rect r, Matrix2D m) => [
    r.topLeft,
    r.topRight,
    r.bottomRight,
    r.bottomLeft,
  ].map(m.apply).toList();

  late final Rect bounds = boundsOf(points);

  static Rect boundsOf(Iterable<Offset> points) {
    var left = double.infinity;
    var top = double.infinity;
    var right = double.negativeInfinity;
    var bottom = double.negativeInfinity;
    for (final p in points) {
      left = math.min(left, p.dx);
      top = math.min(top, p.dy);
      right = math.max(right, p.dx);
      bottom = math.max(bottom, p.dy);
    }
    return left.isFinite ? Rect.fromLTRB(left, top, right, bottom) : Rect.zero;
  }

  double get rotation => doubleOr(_look['rotation'], 0);

  /// Path content in page coordinates. `null` for all other types.
  ///
  /// Old bool shapes have it under `boolContent` instead of `content`.
  late final PathData? pathData = !isPathLike
      ? null
      : _form?.pathData?.map((p) => p + _shift) ??
            PathData.parse(
              type == ShapeType.boolean
                  ? json['content'] ?? json['boolContent']
                  : json['content'],
            );

  /// Corner radii top left, top right, bottom right, bottom left.
  late final List<double> radii = _parseRadii();

  List<double> _parseRadii() {
    if (_look['r1'] == null && _look['r2'] == null) {
      final rx = math.max(0.0, doubleOr(_look['rx'], 0));
      return [rx, rx, rx, rx];
    }
    return [
      for (final key in const ['r1', 'r2', 'r3', 'r4'])
        math.max(0.0, doubleOr(_look[key], 0)),
    ];
  }

  bool get hasRadius => radii.any((r) => r > 0);

  bool get evenOdd {
    final attrs = asJson(_look['svgAttrs']);
    return attrs?['fillRule'] == 'evenodd' ||
        asJson(attrs?['style'])?['fillRule'] == 'evenodd';
  }

  // --- Display ------------------------------------------------------------

  bool get hidden => _look['hidden'] == true;
  bool get blocked => _look['blocked'] == true;

  /// Width and height only change together.
  bool get keepsRatio => _look['proportionLock'] == true;
  bool get isMaskedGroup =>
      type == ShapeType.group && _look['maskedGroup'] == true;
  bool get clipsContent =>
      type == ShapeType.frame && _look['showContent'] != true;
  bool get hasLayout => type == ShapeType.frame && _look['layout'] != null;
  bool get isFlex => type == ShapeType.frame && _look['layout'] == 'flex';

  bool get isGrid => type == ShapeType.frame && _look['layout'] == 'grid';

  /// Lies freely in a layout instead of lining up.
  bool get isAbsolute => _look['layoutItemAbsolute'] == true;

  /// Lines up in the layout of the parent, if it has one.
  bool get inFlow => !hidden && !isAbsolute;
  double get opacity => doubleOr(_look['opacity'], 1).clamp(0.0, 1.0);

  late final List<Json> rawFills = _form?.rawFills ?? asJsonList(json['fills']);
  late final List<Json> rawStrokes =
      _form?.rawStrokes ?? asJsonList(json['strokes']);

  /// Index 0 is on top, as in Penpot's sidebar.
  late final List<PaintSource> fills = _parseFills();

  List<PaintSource> _parseFills() {
    final result = [
      for (final fill in rawFills) ?PaintSource.parse(fill, 'fill'),
    ];
    // Images used to be a shape type of their own with `metadata`.
    final legacyImage = type == ShapeType.image
        ? ImageRef.parse(_look['metadata'])
        : null;
    if (legacyImage != null) result.insert(0, PaintSource(image: legacyImage));
    if (rawFills.isEmpty && _hasSvgPaint) {
      if (SvgPaint.of(json, selrect, 'fill') case final paint?) {
        result.add(PaintSource(svg: paint, opacity: paint.opacity));
      }
    }
    return result;
  }

  /// Whether a fill is set, even one that does not show. An SVG can bring its
  /// own.
  bool get hasFill {
    if (rawFills.isNotEmpty || fills.isNotEmpty) return true;
    final attrs = asJson(_look['svgAttrs']);
    return attrs?['fill'] != null || asJson(attrs?['style'])?['fill'] != null;
  }

  /// Only on single shapes. Embedded SVG draws its colors itself.
  bool get _hasSvgPaint =>
      _look['svgDefs'] != null &&
      type != ShapeType.svgRaw &&
      type != ShapeType.group;

  /// Mask from an SVG that goes by luminance.
  late final SvgMask? svgMask =
      _look['svgDefs'] == null || type == ShapeType.svgRaw
      ? null
      : SvgMask.of(json, selrect);

  /// Whether every side can have a stroke width of its own.
  bool get hasStrokeSides => type == ShapeType.rect || type == ShapeType.frame;

  late final List<StrokeSpec> strokes = _parseStrokes();

  List<StrokeSpec> _parseStrokes() {
    final attrs = _look['svgAttrs'] == null
        ? const <String, String>{}
        : svgNodeAttrs({'attrs': _look['svgAttrs']});
    final pattern = _dashesOf(attrs);
    if (rawStrokes.isEmpty && _hasSvgPaint) {
      if (SvgPaint.of(json, selrect, 'stroke') case final paint?) {
        final cap = attrs['stroke-linecap'];
        return [
          StrokeSpec(
            source: PaintSource(svg: paint, opacity: paint.opacity),
            width: svgLength(attrs['stroke-width']) ?? 1,
            alignment: StrokeAlignment.center,
            style: pattern == null ? StrokeStyle.solid : StrokeStyle.dashed,
            pattern: pattern,
            capStart: cap,
            capEnd: cap,
          ),
        ];
      }
    }
    return [
      for (final stroke in rawStrokes)
        ?StrokeSpec.parse(
          stroke,
          allowSides: hasStrokeSides,
          pattern: pattern,
        ),
    ];
  }

  /// `stroke-dasharray` and `stroke-dashoffset`.
  static DashPattern? _dashesOf(Map<String, String> attrs) {
    var steps = svgNumbers(attrs['stroke-dasharray'] ?? '');
    if (steps.any((step) => step < 0) || steps.every((step) => step == 0)) {
      return null;
    }
    if (steps.length.isOdd) steps = [...steps, ...steps];
    final offset = svgLength(attrs['stroke-dashoffset']) ?? 0;
    return (steps: steps, offset: offset % steps.reduce((a, b) => a + b));
  }

  late final List<Json> rawShadows =
      _form?.rawShadows ?? asJsonList(json['shadow']);

  late final List<ShadowSpec> shadows =
      _form?.shadows ??
      [for (final shadow in rawShadows) ?ShadowSpec.parse(shadow)];

  /// `stdDeviation` of the layer blur, 0 without blur.
  double get layerBlur {
    final blur = asJson(_look['blur']);
    if (blur == null || blur['hidden'] == true) return 0;
    return blur['type'] == 'background-blur' ? 0 : doubleOr(blur['value'], 0);
  }

  /// Blur for everything behind the shape, 0 without one.
  double get backgroundBlur {
    final layer = asJson(_look['blur']);
    // Older files keep it in the place of the other one.
    final blur =
        asJson(_look['backgroundBlur']) ??
        (layer?['type'] == 'background-blur' ? layer : null);
    if (blur == null || blur['hidden'] == true) return 0;
    return doubleOr(blur['value'], 0);
  }

  /// Its `stdDeviation`. Only Penpot's new renderer knows it, so the conversion
  /// of Skia applies here and not that of the SVG filters.
  double get backgroundSigma =>
      backgroundBlur > 0 ? backgroundBlur / math.sqrt(3) + 0.5 : 0;

  late final BlendMode blendMode = switch (_look['blendMode']) {
    'darken' => BlendMode.darken,
    'multiply' => BlendMode.multiply,
    'color-burn' => BlendMode.colorBurn,
    'lighten' => BlendMode.lighten,
    'screen' => BlendMode.screen,
    'color-dodge' => BlendMode.colorDodge,
    'overlay' => BlendMode.overlay,
    'soft-light' => BlendMode.softLight,
    'hard-light' => BlendMode.hardLight,
    'difference' => BlendMode.difference,
    'exclusion' => BlendMode.exclusion,
    'hue' => BlendMode.hue,
    'saturation' => BlendMode.saturation,
    'color' => BlendMode.color,
    'luminosity' => BlendMode.luminosity,
    _ => BlendMode.srcOver,
  };

  late final TextContent text =
      _form?.text ??
      TextContent.parse(type == ShapeType.text ? json['content'] : null);

  // --- Components ---------------------------------------------------------

  bool get isComponentRoot => _look['componentId'] != null;
  bool get isMainComponent => _look['mainInstance'] == true;

  /// Part of a component copy. Changes have to end up in `touched` then.
  bool get isCopy => _look['shapeRef'] != null;

  bool get isVariantContainer => _look['isVariantContainer'] == true;

  // --- Changes ------------------------------------------------------------

  /// New instance with changed attributes. [touch] names Penpot's sync group,
  /// e.g. `fill-group`. Without this entry, the next sync would overwrite the
  /// change on a component copy.
  Shape patched(
    Json patch, {
    Iterable<String> remove = const [],
    String? touch,
  }) {
    final next = {...json, ...patch};
    remove.forEach(next.remove);
    if (touch != null && isCopy) {
      final touched = asStringList(json['touched']);
      if (!touched.contains(touch)) next['touched'] = [...touched, touch];
      next.remove('remoteSynced');
    }
    return Shape(next);
  }

  Shape translated(double dx, double dy, {String? touch}) {
    if (touch == null || !isCopy) {
      final shift = _shift + Offset(dx, dy);
      return Shape._moved(form, shift, isArranged: isArranged);
    }
    final moved = Shape(_shiftedBy(Offset(dx, dy))).patched(
      const {},
      touch: touch,
    );
    return isArranged ? moved.arranged : moved;
  }

  Json _shiftedBy(Offset by) {
    final Offset(:dx, :dy) = by;
    final patch = <String, dynamic>{
      'selrect': _shiftRect(
        asJson(json['selrect']) ?? rectToJson(selrect),
        dx,
        dy,
      ),
      'points': [for (final p in points) pointToJson(p.translate(dx, dy))],
    };
    if (json['x'] != null) patch['x'] = doubleOr(json['x'], 0) + dx;
    if (json['y'] != null) patch['y'] = doubleOr(json['y'], 0) + dy;
    if (isPathLike) _patchContent(patch, (p) => p.translate(dx, dy));
    if (json['positionData'] is List) {
      patch['positionData'] = [
        for (final run in asJsonList(json['positionData']))
          {
            ...run,
            'x': doubleOr(run['x'], 0) + dx,
            'y': doubleOr(run['y'], 0) + dy,
          },
      ];
    }
    return {...json, ...patch};
  }

  /// Applies a mapping in page coordinates and derives rectangle and transform
  /// from the new corners, like `apply-transform` in Penpot.
  ///
  /// [growType] sets how text grows. If it is not given, Penpot's rule applies:
  /// text resized by hand no longer grows along.
  Shape mapped(Matrix2D t, {String? touch, String? growType}) {
    if (t.isTranslation && growType == null) {
      return translated(t.e, t.f, touch: touch);
    }
    final corners = [for (final p in points) _clean(t.apply(p))];
    final center = corners.reduce((a, b) => a + b) / 4;
    final x = corners[1] - corners[0];
    final y = corners[3] - corners[0];
    // When rotating, only the last bit changes, that one stays from the file.
    double keep(double now, double old) => (now - old).abs() < 1e-6 ? old : now;
    final w = math.max(0.01, keep(x.distance, selrect.width));
    final h = math.max(0.01, keep(y.distance, selrect.height));
    // For shapes pressed flat the direction is undefined, the old one stays
    // then.
    var next = x.distance < 1e-6 || y.distance < 1e-6
        ? transform
        : Matrix2D(x.dx / w, x.dy / w, y.dx / h, y.dy / h, 0, 0);
    if (next.isIdentity) next = Matrix2D.identity;

    final rect = Rect.fromCenter(center: center, width: w, height: h);
    final patch = <String, dynamic>{
      'selrect': rectToJson(rect),
      'points': [for (final p in corners) pointToJson(p)],
      'transform': next.toJson(),
      'transformInverse': next.inverted().toJson(),
    };
    if (isPathLike) {
      _patchContent(patch, t.apply);
    } else {
      patch.addAll({'x': rect.left, 'y': rect.top, 'width': w, 'height': h});
    }
    if (t.a * t.d - t.b * t.c < 0) {
      // The axis is flipped whose edge now rather points back.
      double turn(Offset now, Offset old) => now.dx * old.dx + now.dy * old.dy;
      final vertical =
          turn(y, points[3] - points[0]) * w * w <
          turn(x, points[1] - points[0]) * h * h;
      final flag = vertical ? 'flipY' : 'flipX';
      patch[flag] = json[flag] != true;
      patch['rotation'] = (360 - rotation) % 360;
    }
    if (type == ShapeType.text) {
      patch['growType'] =
          growType ??
          _nextGrowType(
            widthChanged: (w - selrect.width).abs() > 0.01,
            heightChanged: (h - selrect.height).abs() > 0.01,
          );
    }
    // The measured text lines no longer fit. Without them, Penpot wraps again.
    return patched(patch, remove: const ['positionData'], touch: touch);
  }

  /// Rotates rigidly around [center]. `rotation` counts along, as it does in
  /// Penpot for children of a rotated board.
  Shape rotated(double degrees, Offset center, {String? touch}) {
    final next = mapped(
      Matrix2D.rotation(degrees).around(center),
      touch: touch,
    );
    var angle = (rotation + degrees) % 360;
    if ((angle - angle.roundToDouble()).abs() < 1e-6) {
      angle = angle.roundToDouble() % 360;
    }
    return next.patched({'rotation': angle});
  }

  /// Turn 599.9999999999999 back into 600, otherwise the noise builds up in the
  /// file with every change.
  static Offset _clean(Offset p) {
    double snap(double v) =>
        (v - v.roundToDouble()).abs() < 1e-6 ? v.roundToDouble() : v;
    return Offset(snap(p.dx), snap(p.dy));
  }

  /// `next-grow-type` from Penpot.
  String _nextGrowType({
    required bool widthChanged,
    required bool heightChanged,
  }) {
    final current = json['growType'] as String? ?? 'fixed';
    if (current == 'fixed' || heightChanged) return 'fixed';
    return widthChanged ? 'auto-height' : current;
  }

  /// Sets the rectangle anew in its own coordinate system without rotation.
  Shape withLocalRect(Rect rect, {String? touch, String? growType}) {
    final old = selrect;
    final sx = old.width == 0 ? 1.0 : rect.width / old.width;
    final sy = old.height == 0 ? 1.0 : rect.height / old.height;
    final local = Matrix2D(
      sx,
      0,
      0,
      sy,
      rect.left - old.left * sx,
      rect.top - old.top * sy,
    );
    return mapped(
      matrix.multiply(local).multiply(inverseMatrix),
      touch: touch,
      growType: growType,
    );
  }

  /// Fits a group to its children, like `update-group-selrect` in Penpot.
  Shape fittedTo(Iterable<Offset> childPoints) {
    if (childPoints.isEmpty) return this;
    final base = boundsOf(childPoints.map(inverseMatrix.apply));
    final corners = cornersOf(base, matrix);
    final center = corners.reduce((a, b) => a + b) / 4;
    final rect = Rect.fromCenter(
      center: center,
      width: base.width,
      height: base.height,
    );
    return patched({
      'selrect': rectToJson(rect),
      'points': [for (final p in corners) pointToJson(p)],
      if (json['x'] != null) 'x': rect.left,
      if (json['y'] != null) 'y': rect.top,
      if (json['width'] != null) 'width': rect.width,
      if (json['height'] != null) 'height': rect.height,
    });
  }

  /// New path in page coordinates. Rectangle and corners follow it, rotation
  /// and flipping stay, like `update-geometry` in Penpot.
  Shape withPath(PathData path, {String? touch}) {
    final next = patched(
      {'content': path.toJson()},
      remove: const ['boolContent'],
      touch: touch,
    );
    // Without an area and a line there is no rectangle, the old one stays then.
    if (path.isEmpty) return next;
    final local = matrix.isIdentity ? path : path.map(inverseMatrix.apply);
    final box = local.bounds;
    return next.fittedTo(
      cornersOf(
        box.topLeft &
            Size(math.max(box.width, 0.01), math.max(box.height, 0.01)),
        matrix,
      ),
    );
  }

  void _patchContent(Json patch, Offset Function(Offset p) f) {
    for (final key in const ['content', 'boolContent']) {
      final source = json[key];
      if (source != null) patch[key] = PathData.parse(source).map(f).toJson();
    }
  }

  static Json _shiftRect(Json r, double dx, double dy) {
    final x = doubleOr(r['x'], 0) + dx;
    final y = doubleOr(r['y'], 0) + dy;
    final w = doubleOr(r['width'], 0);
    final h = doubleOr(r['height'], 0);
    return {...r, 'x': x, 'y': y, 'x1': x, 'y1': y, 'x2': x + w, 'y2': y + h};
  }

  static Json rectToJson(Rect r) => {
    'x': r.left,
    'y': r.top,
    'width': r.width,
    'height': r.height,
    'x1': r.left,
    'y1': r.top,
    'x2': r.right,
    'y2': r.bottom,
  };

  static Json pointToJson(Offset p) => {'x': p.dx, 'y': p.dy};
}
