import 'json_utils.dart';

// SVG nodes the way Penpot stores them in JSON: name, attributes and content.

/// Whether an element draws nothing on its own.
bool isInvisibleSvg(String tag) => const {
  'defs', 'style', 'title', 'desc', 'metadata', 'script', //
  'foreignObject', 'animate', 'animateMotion', 'animateTransform', 'set',
}.contains(tag);

/// Text of a node with its content.
void writeSvgContent(Json node, StringBuffer out) {
  final content = node['content'];
  for (final child in content is List ? content : [content]) {
    if (child is String) {
      out.write(escapeSvg(child));
    } else if (asJson(child) case final inner?) {
      writeSvgNode(inner, out);
    }
  }
}

void writeSvgNode(Json node, StringBuffer out) {
  final tag = node['tag'];
  if (tag is! String || (isInvisibleSvg(tag) && tag != 'defs')) return;
  final body = StringBuffer();
  writeSvgContent(node, body);
  writeSvgTag(
    tag,
    {
      ...svgNodeAttrs(node),
      if (node['id'] is String) 'id': node['id'] as String,
    },
    '$body',
    out,
  );
}

void writeSvgTag(
  String tag,
  Map<String, String> attrs,
  String body,
  StringBuffer out,
) {
  if (!_name.hasMatch(tag)) return;
  out.write('<$tag');
  attrs.forEach((key, value) {
    if (_name.hasMatch(key)) out.write(' $key="${escapeSvg(value)}"');
  });
  out.write(body.isEmpty ? '/>' : '>$body</$tag>');
}

final RegExp _name = RegExp(r'^[A-Za-z_][\w:.-]*$');

Map<String, String> svgNodeAttrs(Json node) {
  final result = <String, String>{};
  void add(String key, Object? value) {
    if (value is String || value is num) result[_attribute(key)] = '$value';
  }

  for (final MapEntry(:key, :value)
      in (asJson(node['attrs']) ?? const {}).entries) {
    // Styles are an object of their own, as attributes they have the same
    // effect.
    if (key == 'style') {
      asJson(value)?.forEach(add);
      if (value is String) result['style'] = value;
    } else {
      add(key, value);
    }
  }
  return result;
}

/// Penpot's JSON writes all keys in camel case, SVG only some.
String _attribute(String key) {
  if (_camelCase.contains(key)) return key;
  if (key == 'xlinkHref') return 'xlink:href';
  return key.replaceAllMapped(
    RegExp('[A-Z]'),
    (m) => '-${m[0]!.toLowerCase()}',
  );
}

const Set<String> _camelCase = {
  'baseFrequency', 'clipPathUnits', 'diffuseConstant', 'edgeMode', //
  'filterUnits', 'gradientTransform', 'gradientUnits', 'kernelMatrix',
  'lengthAdjust', 'limitingConeAngle', 'markerHeight', 'markerUnits',
  'markerWidth', 'maskContentUnits', 'maskUnits', 'numOctaves', 'pathLength',
  'patternContentUnits', 'patternTransform', 'patternUnits',
  'preserveAspectRatio', 'primitiveUnits', 'refX', 'refY', 'spreadMethod',
  'startOffset', 'stdDeviation', 'stitchTiles', 'surfaceScale', 'tableValues',
  'targetX', 'targetY', 'textLength', 'viewBox', 'xChannelSelector',
  'yChannelSelector',
};

String escapeSvg(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// Node of [attrs] and [content], without attributes that Penpot does not know.
/// With a foreign one, the file could no longer be opened there.
Json svgNode(
  String tag,
  Map<String, String?> attrs, [
  List<Object> content = const [],
]) => {
  'tag': tag,
  'attrs': {
    for (final MapEntry(:key, :value) in attrs.entries)
      if (value != null && _stored.contains(plainSvgName(key)))
        svgAttrKey(key): value,
  },
  if (content.isNotEmpty) 'content': content,
};

/// `stroke-width` is called `strokeWidth` in the JSON.
String svgAttrKey(String name) => name.replaceAllMapped(
  RegExp('[-:]([a-z])'),
  (match) => match[1]!.toUpperCase(),
);

/// Name without its spelling. Penpot changes it when reading and writing.
String plainSvgName(String name) =>
    name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

/// Attributes from `svg-stored-attr-keys` in Penpot's `svg.cljc`.
const Set<String> _stored = {
  'accentheight', 'accumulate', 'additive', 'alignmentbaseline', //
  'alphabetic', 'amplitude', 'arabicform', 'ascent', 'attributename',
  'attributetype', 'azimuth', 'basefrequency', 'baselineshift',
  'baseprofile', 'bbox', 'begin', 'bias', 'by', 'calcmode', 'capheight',
  'clip', 'clippath', 'clippathunits', 'cliprule', 'color',
  'colorinterpolation', 'colorinterpolationfilters', 'colorprofile',
  'colorrendering', 'contentscripttype', 'contentstyletype', 'cursor', 'cx',
  'cy', 'd', 'descent', 'diffuseconstant', 'direction', 'display', 'divisor',
  'dominantbaseline', 'dur', 'dx', 'dy', 'edgemode', 'elevation',
  'enablebackground', 'end', 'exponent', 'externalresourcesrequired', 'fill',
  'fillopacity', 'fillrule', 'filter', 'filterres', 'filterunits',
  'floodcolor', 'floodopacity', 'fontfamily', 'fontsize', 'fontsizeadjust',
  'fontstretch', 'fontstyle', 'fontvariant', 'fontweight', 'format', 'from',
  'fx', 'fy', 'g1', 'g2', 'glyphname', 'glyphorientationhorizontal',
  'glyphorientationvertical', 'glyphref', 'gradienttransform',
  'gradientunits', 'hanging', 'height', 'horizadvx', 'horizoriginx',
  'horizoriginy', 'href', 'id', 'ideographic', 'imagerendering', 'in', 'in2',
  'intercept', 'k', 'k1', 'k2', 'k3', 'k4', 'kernelmatrix',
  'kernelunitlength', 'kerning', 'keypoints', 'keysplines', 'keytimes',
  'lang', 'lengthadjust', 'letterspacing', 'lightingcolor',
  'limitingconeangle', 'local', 'markerend', 'markerheight', 'markermid',
  'markerstart', 'markerunits', 'markerwidth', 'mask', 'maskcontentunits',
  'masktype', 'maskunits', 'mathematical', 'max', 'media', 'method', 'min',
  'mode', 'name', 'numoctaves', 'offset', 'opacity', 'operator', 'order',
  'orient', 'orientation', 'origin', 'overflow', 'overlineposition',
  'overlinethickness', 'panose1', 'path', 'pathlength',
  'patterncontentunits', 'patterntransform', 'patternunits', 'pointerevents',
  'points', 'pointsatx', 'pointsaty', 'pointsatz', 'preservealpha',
  'preserveaspectratio', 'primitiveunits', 'r', 'radius', 'refx', 'refy',
  'renderingintent', 'repeatcount', 'repeatdur', 'requiredextensions',
  'requiredfeatures', 'restart', 'result', 'rotate', 'rx', 'ry', 'scale',
  'seed', 'shaperendering', 'slope', 'spacing', 'specularconstant',
  'specularexponent', 'spreadmethod', 'startoffset', 'stddeviation', 'stemh',
  'stemv', 'stitchtiles', 'stopcolor', 'stopopacity',
  'strikethroughposition', 'strikethroughthickness', 'string', 'stroke',
  'strokedasharray', 'strokedashoffset', 'strokelinecap', 'strokelinejoin',
  'strokemiterlimit', 'strokeopacity', 'strokewidth', 'surfacescale',
  'systemlanguage', 'tablevalues', 'target', 'targetx', 'targety',
  'textanchor', 'textdecoration', 'textlength', 'textrendering', 'title',
  'to', 'transform', 'type', 'u1', 'u2', 'underlineposition',
  'underlinethickness', 'unicode', 'unicodebidi', 'unicoderange',
  'unitsperem', 'valphabetic', 'values', 'version', 'vertadvy',
  'vertoriginx', 'vertoriginy', 'vhanging', 'videographic', 'viewbox',
  'viewtarget', 'visibility', 'vmathematical', 'width', 'widths',
  'wordspacing', 'writingmode', 'x', 'x1', 'x2', 'xchannelselector',
  'xheight', 'xlinkactuate', 'xlinkarcrole', 'xlinkhref', 'xlinkrole',
  'xlinkshow', 'xlinktitle', 'xlinktype', 'xmlbase', 'xmllang', 'xmlnsxlink',
  'xmlspace', 'y', 'y1', 'y2', 'ychannelselector', 'z', 'zoomandpan',
};
