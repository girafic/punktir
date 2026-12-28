import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../format/document_edit.dart';
import '../format/json_utils.dart';
import '../format/penpot_package.dart';
import '../format/svg_document.dart';
import '../format/svg_nodes.dart';
import '../geometry/combine.dart';
import '../geometry/edge.dart';
import '../l10n/l10n.dart';
import '../model/css_color.dart';
import '../model/matrix2d.dart';
import '../model/path_data.dart';
import '../model/shape.dart';
import '../model/svg_path.dart';
import '../render/text_layout.dart';
import 'fonts.dart';
import 'outline.dart';
import 'palette.dart';
import 'shape_factory.dart';
import 'text_edit.dart';

part 'svg_import_effects.dart';
part 'svg_import_geometry.dart';
part 'svg_import_kept.dart';
part 'svg_import_markers.dart';
part 'svg_import_paint.dart';
part 'svg_import_text.dart';

/// SVG file, ready for inserting.
class SvgFile {
  SvgFile._(this.name, this.document, this.images);

  /// Reads [text] at once, images are left out.
  factory SvgFile.plain(String text, {required String name}) =>
      SvgFile._(name, SvgDocument.parse(text), const {});

  /// Reads [text]. [decode] unpacks images, that only works asynchronously.
  /// [load] gets those that are only linked, from the internet. Throws a
  /// [PenpotFormatException] if it is no SVG.
  static Future<SvgFile> read(
    String text, {
    required String name,
    required Future<ImageAsset?> Function(String name, Uint8List bytes) decode,
    Future<Uint8List?> Function(Uri address)? load,
  }) async {
    final document = SvgDocument.parse(text);
    final names = <String, String?>{};
    for (final element in document.root.all) {
      final href = element['href'];
      if (element.tag != 'image' || href == null) continue;
      names.putIfAbsent(href, () => element['id']);
    }
    final images = <String, ImageAsset>{};
    await Future.wait([
      for (final MapEntry(key: href, value: name) in names.entries)
        () async {
          final address = linkOf(href);
          final bytes = address == null
              ? _embedded(href)
              : await load?.call(address);
          if (bytes == null) return;
          final image = await decode(
            name ?? (address == null ? tr('Image') : _titleOf(address)),
            bytes,
          );
          if (image != null) images[href] = image;
        }(),
    ]);
    return SvgFile._(name, document, images);
  }

  /// Address of an image that is only linked, otherwise `null`.
  static Uri? linkOf(String href) {
    final uri = Uri.tryParse(href.trim());
    return uri != null &&
            (uri.isScheme('http') || uri.isScheme('https')) &&
            uri.host.isNotEmpty
        ? uri
        : null;
  }

  /// Name of the file at [address] without its extension.
  static String _titleOf(Uri address) {
    final file = address.pathSegments.lastOrNull ?? '';
    final title = file.replaceFirst(RegExp(r'\.[^.]*$'), '');
    return title.isEmpty ? tr('Image') : title;
  }

  static Uint8List? _embedded(String href) {
    if (!href.startsWith('data:')) return null;
    try {
      return UriData.parse(href.replaceAll(RegExp(r'\s'), '')).contentAsBytes();
    } on FormatException {
      return null;
    }
  }

  final String name;
  final SvgDocument document;

  /// Images by their address.
  final Map<String, ImageAsset> images;

  Size get size => document.viewBox.size;
}

/// Result of [svgShapes]: all shapes, the group around them, what could not be
/// taken over, and what the editor does not draw but Penpot does.
typedef SvgShapes = ({
  Map<String, Shape> shapes,
  String rootId,
  Set<String> skipped,
  Set<String> onlyInPenpot,
});

/// Turns [file] into a group of editable shapes whose viewport starts at
/// [topLeft].
///
/// The structure follows `shapes_builder.cljc` from Penpot: every SVG group
/// becomes a group, a hidden rectangle holds the size of the SVG. Unlike there,
/// gradients, clipping and shadows become Penpot's own ones where possible.
/// Only the rest is attached as an SVG attribute, as there.
SvgShapes svgShapes(
  SvgFile file, {
  required Shape parent,
  required Offset topLeft,
  required Iterable<FontFamily> fonts,
  required Json Function(ImageAsset image) addImage,
}) => _Builder(file, parent, fonts, addImage).build(topLeft);

/// Attributes that children inherit.
const Set<String> _inherited = {
  'fill',
  'fill-opacity',
  'fill-rule',
  'clip-rule',
  'stroke',
  'stroke-width',
  'stroke-opacity',
  'stroke-linecap',
  'stroke-linejoin',
  'stroke-dasharray',
  'stroke-dashoffset',
  'marker-start',
  'marker-mid',
  'marker-end',
  'color',
  'visibility',
  'font-family',
  'font-size',
  'font-weight',
  'font-style',
  'letter-spacing',
  'text-anchor',
  'text-decoration',
  'text-transform',
};

const Set<String> _blendModes = {
  'darken', 'multiply', 'color-burn', 'lighten', 'screen', 'color-dodge', //
  'overlay', 'soft-light', 'hard-light', 'difference', 'exclusion', 'hue',
  'saturation', 'color', 'luminosity',
};

typedef _Values = Map<String, String>;

class _Builder {
  _Builder(this.file, this.parent, this.fonts, this.addImage)
    : frameId = frameIdUnder(parent);

  final SvgFile file;
  final Shape parent;
  final Iterable<FontFamily> fonts;
  final Json Function(ImageAsset image) addImage;
  final String frameId;

  final Map<String, Shape> _shapes = {};
  final Map<String, Json> _references = {};

  /// What is missing, in the order of occurrence.
  final Set<String> _skipped = {};
  final Set<String> _onlyInPenpot = {};

  /// Elements that are currently drawn through `<use>`. Circular references end
  /// there.
  final Set<SvgElement> _using = {};

  /// Reference for percentages: the nearest viewport above.
  late Size _space = _view.size;

  /// Font size here and at the very top, for `em` and `rem`.
  double _em = 16;
  double _rootEm = 16;

  /// Whether a clip is being created. Only the outlines count in it.
  bool _clipping = false;

  SvgDocument get _document => file.document;
  Rect get _view => _document.viewBox;

  SvgShapes build(Offset topLeft) {
    final root = _document.root;
    final id = newId();
    final matrix = Matrix2D(
      1,
      0,
      0,
      1,
      topLeft.dx - _view.left,
      topLeft.dy - _view.top,
    );
    final values = _inherit(root, const {});
    _em = _rootEm = _fontSize(values);
    final children = _childrenOf(root, values, matrix, id);
    if (children.isEmpty) {
      throw PenpotFormatException(
        tr('There is nothing in this SVG that can be imported.'),
      );
    }
    // Groups are as large as their content. The empty margin of an icon would
    // be lost otherwise.
    final background = _add(
      createShape(
        id: newId(),
        tool: EditorTool.rect,
        rect: topLeft & _view.size,
        parent: parent,
      ).patched({'name': 'base-background', 'fills': <Json>[], 'hidden': true}),
      id,
    );
    _group(id, file.name, parent.id, [background, ...children]);
    final whole = _withEffects(root, id, parent.id, matrix);
    return (
      shapes: _shapes,
      rootId: whole,
      skipped: _skipped,
      onlyInPenpot: _onlyInPenpot,
    );
  }

  // --- Structure ----------------------------------------------------------

  String _add(Shape shape, String parentId) {
    _shapes[shape.id] = shape.patched({
      'parentId': parentId,
      'frameId': frameId,
    });
    return shape.id;
  }

  String _group(
    String id,
    String name,
    String parentId,
    List<String> children, {
    bool masked = false,
  }) {
    for (final child in children) {
      _shapes[child] = _shapes[child]!.patched({'parentId': id});
    }
    return _add(
      createGroup(id: id, name: name, rect: Rect.zero, parent: parent)
          .patched({'shapes': children, if (masked) 'maskedGroup': true})
          .fittedTo([
            for (final child in masked ? children.take(1) : children)
              ..._shapes[child]!.points,
          ]),
      parentId,
    );
  }

  _Values _inherit(SvgElement element, _Values from) {
    final result = {...from};
    final fontSize = _fontSize(from);
    element.values.forEach((key, value) {
      if (!_inherited.contains(key) || value == 'inherit') return;
      if (key == 'color' && value.toLowerCase() == 'currentcolor') return;
      result[key] = value;
    });
    // `em` and percentages refer to the font size above.
    if (element['font-size'] case final size? when size != 'inherit') {
      final own = svgLength(
        size,
        whole: fontSize,
        fontSize: fontSize,
        rootSize: _rootEm,
      );
      result['font-size'] = '${own ?? fontSize}';
    }
    return result;
  }

  /// What [element] inherits at its place in the file. Gradients, masks and
  /// clips follow this, not where they are used.
  _Values _contextOf(SvgElement element) {
    final above = element.parent;
    return above == null ? const {} : _inherit(above, _contextOf(above));
  }

  List<String> _childrenOf(
    SvgElement element,
    _Values values,
    Matrix2D matrix,
    String parentId,
  ) => [
    for (final child in element.children)
      ?_visit(child, values, matrix, parentId),
  ];

  /// Shape for [element] with everything inside, or `null` if it shows nothing.
  String? _visit(
    SvgElement element,
    _Values inherited,
    Matrix2D outer,
    String parentId,
  ) {
    final values = _inherit(element, inherited);
    final hidden =
        element['display'] == 'none' ||
        const {'hidden', 'collapse'}.contains(values['visibility']);
    if (_clipping && hidden || !_isUnderstood(element['systemLanguage'])) {
      return null;
    }
    final em = _em;
    _em = _fontSize(values);
    try {
      final matrix = outer.multiply(_transformOf(element));
      final id = _shapeFor(element, values, matrix, parentId);
      if (id == null) return null;
      final shape = _shapes[id]!;
      if (hidden &&
          (shape.type != ShapeType.group || element['display'] == 'none')) {
        _shapes[id] = shape.patched({'hidden': true});
      }
      return _withEffects(element, id, parentId, matrix);
    } finally {
      _em = em;
    }
  }

  String? _shapeFor(
    SvgElement element,
    _Values values,
    Matrix2D matrix,
    String parentId,
  ) {
    switch (element.tag) {
      case 'g' || 'a':
        final id = newId();
        final children = _childrenOf(element, values, matrix, id);
        return children.isEmpty
            ? null
            : _group(id, _nameOf(element), parentId, children);
      case 'svg':
        return _framed(element, null, values, matrix, parentId);
      case 'switch':
        // Only the first one that works without extensions counts.
        for (final child in element.children) {
          if (_canShow(child)) return _visit(child, values, matrix, parentId);
        }
        return null;
      case 'use':
        return _use(element, values, matrix, parentId);
      case 'rect' ||
          'circle' ||
          'ellipse' ||
          'line' ||
          'polyline' ||
          'polygon' ||
          'path':
        return _painted(element, values, matrix, parentId);
      case 'text':
        return _text(element, values, matrix, parentId);
      case 'image':
        return _image(element, matrix, parentId);
      case 'foreignObject':
        return _skip('HTML');
      default:
        return null;
    }
  }

  Null _skip(String what) {
    _skipped.add(what);
    return null;
  }

  /// `transform` of [element] around its `transform-origin`.
  Matrix2D _transformOf(SvgElement element) {
    final matrix = svgTransform(element['transform']);
    final origin = element['transform-origin'];
    if (origin == null || matrix.isIdentity) return matrix;
    final box = element['transform-box'] == 'fill-box'
        ? _boxOf(element) ?? Rect.zero
        : Offset.zero & _space;
    final words = origin.split(RegExp(r'\s+'));
    if (const {'top', 'bottom'}.contains(words.first) ||
        words.length > 1 && const {'left', 'right'}.contains(words[1])) {
      words
        ..insert(0, words.length > 1 ? words.removeAt(1) : 'center')
        ..length = 2;
    }
    double at(int i, double whole) =>
        switch (i < words.length ? words[i] : 'center') {
          'left' || 'top' => 0,
          'center' => whole / 2,
          'right' || 'bottom' => whole,
          final value => _measure(value, whole),
        };
    return matrix.around(
      box.topLeft + Offset(at(0, box.width), at(1, box.height)),
    );
  }

  String? _use(
    SvgElement use,
    _Values values,
    Matrix2D matrix,
    String parentId,
  ) {
    final target = _document.byId[svgReference(use['href'])];
    if (target == null || !_using.add(target)) return null;
    final at = matrix.multiply(
      _shift(
        _measure(use['x'], _space.width),
        _measure(use['y'], _space.height),
      ),
    );
    try {
      if (target.tag != 'symbol' && target.tag != 'svg') {
        return _visit(target, values, at, parentId);
      }
      final id = _framed(target, use, _inherit(target, values), at, parentId);
      return id == null ? null : _withEffects(target, id, parentId, at);
    } finally {
      _using.remove(target);
    }
  }

  double _measure(String? value, double whole, [double fallback = 0]) =>
      svgLength(value, whole: whole, fontSize: _em, rootSize: _rootEm) ??
      fallback;

  /// Reference for percentages that mean neither width nor height.
  double get _diagonal => math.sqrt(
    (_space.width * _space.width + _space.height * _space.height) / 2,
  );

  /// Content of an `svg` or `symbol` in its viewport. If it is shown through
  /// [use], the size given there takes precedence.
  String? _framed(
    SvgElement element,
    SvgElement? use,
    _Values values,
    Matrix2D matrix,
    String parentId,
  ) {
    double side(String key, double whole) =>
        svgLength(use?[key], whole: whole, fontSize: _em) ??
        _measure(element[key], whole, whole);
    final nested = element.tag == 'svg';
    final target = Rect.fromLTWH(
      nested ? _measure(element['x'], _space.width) : 0,
      nested ? _measure(element['y'], _space.height) : 0,
      side('width', _space.width),
      side('height', _space.height),
    );
    if (target.width <= 0 || target.height <= 0) return null;
    final box = SvgDocument.viewBoxOf(element);
    final inner = matrix.multiply(
      box == null
          ? _shift(target.left, target.top)
          : _fitted(box, target, element['preserveAspectRatio']).matrix,
    );
    final id = newId();
    final space = _space;
    _space = (box ?? target).size;
    final List<String> children;
    try {
      children = _childrenOf(element, values, inner, id);
    } finally {
      _space = space;
    }
    if (children.isEmpty) return null;
    final group = _group(id, _nameOf(use ?? element), parentId, children);
    return const {'visible', 'auto'}.contains(element['overflow'])
        ? group
        : _within(target, matrix, group, parentId);
  }

  /// Clips [id] to [area] in the coordinates of [matrix].
  String _within(Rect area, Matrix2D matrix, String id, String parentId) {
    final mask = _isSkewed(matrix)
        ? _pathShape(
            PathData([
              PathSegment.move(area.left, area.top),
              PathSegment.line(area.right, area.top),
              PathSegment.line(area.right, area.bottom),
              PathSegment.line(area.left, area.bottom),
              const PathSegment.close(),
            ], asString: true).map(matrix.apply),
          )
        : _placed(EditorTool.rect, area, matrix);
    if (mask == null) return id;
    return _masked(
      _add(
        mask.patched({
          'name': tr('clipping'),
          'fills': const [_solid],
        }),
        parentId,
      ),
      id,
      parentId,
    );
  }

  /// Puts [mask] below [id], unless it shows everything anyway.
  String _masked(String mask, String id, String parentId) {
    if (_covers(mask, id)) {
      _drop(mask);
      return id;
    }
    return _group(newId(), _shapes[id]!.name, parentId, [
      mask,
      id,
    ], masked: true);
  }
}

/// Name as in Penpot: the label from Inkscape, otherwise the ID.
String _nameOf(SvgElement element) =>
    element['inkscape:label'] ??
    element['sodipodi:label'] ??
    element['id'] ??
    'svg-${element.tag}';

double _fontSize(_Values values) => svgLength(values['font-size']) ?? 16;

bool _canShow(SvgElement element) =>
    (element['requiredExtensions'] ?? '').isEmpty &&
    element.tag != 'foreignObject' &&
    _isUnderstood(element['systemLanguage']);

bool _isUnderstood(String? languages) =>
    languages == null ||
    languages
        .split(',')
        .any(
          (language) => const {
            'de',
            'en',
          }.contains(language.trim().toLowerCase().split('-').first),
        );

Matrix2D _shift(double x, double y) => Matrix2D(1, 0, 0, 1, x, y);

/// Fits [box] into [target] by `preserveAspectRatio`.
({Matrix2D matrix, bool slice}) _fitted(Rect box, Rect target, String? rule) {
  var sx = target.width / box.width;
  var sy = target.height / box.height;
  final slice = rule?.contains('slice') ?? false;
  if (rule?.trim() != 'none') {
    sx = sy = slice ? math.max(sx, sy) : math.min(sx, sy);
  }
  double shift(String axis, double space) => switch (rule) {
    final text? when text.contains('${axis}Min') => 0,
    final text? when text.contains('${axis}Max') => space,
    _ => space / 2,
  };
  final dx = shift('x', target.width - box.width * sx);
  final dy = shift('Y', target.height - box.height * sy);
  return (
    matrix: Matrix2D(
      sx,
      0,
      0,
      sy,
      target.left + dx - box.left * sx,
      target.top + dy - box.top * sy,
    ),
    slice: slice,
  );
}
