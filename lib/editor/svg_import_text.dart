part of 'svg_import.dart';

/// Text.
extension _Text on _Builder {
  /// Text with a position of its own starts a new layer, everything else
  /// belongs to the current one.
  String? _text(
    SvgElement element,
    _Values values,
    Matrix2D matrix,
    String parentId,
  ) {
    final keep = element['xml:space'] == 'preserve';
    // [guide] is the path the line stands on.
    final lines =
        <
          ({
            Offset at,
            _Values values,
            List<(String, _Values)> runs,
            SvgElement? guide,
          })
        >[
          (
            at: Offset(
              _first(element['x'], _space.width) + _first(element['dx'], 1),
              _first(element['y'], _space.height) + _first(element['dy'], 1),
            ),
            values: values,
            runs: [],
            guide: null,
          ),
        ];
    void read(SvgElement node, _Values values) {
      for (final part in node.content) {
        if (part is String) {
          final text = part.replaceAll(
            keep ? RegExp(r'[\r\n\t]') : RegExp(r'\s+'),
            ' ',
          );
          lines.last.runs.add((text, values));
        } else if (part is SvgElement && part.tag == 'tspan' ||
            part is SvgElement && part.tag == 'a') {
          final own = _inherit(part, values);
          if (part['display'] == 'none') continue;
          if (part['x'] != null || part['y'] != null) {
            final size = _fontSize(own);
            final from = lines.last.at;
            lines.add((
              at: Offset(
                (part['x'] == null
                        ? from.dx
                        : _first(part['x'], _space.width)) +
                    _first(part['dx'], 1, size),
                (part['y'] == null
                        ? from.dy
                        : _first(part['y'], _space.height)) +
                    _first(part['dy'], 1, size),
              ),
              values: own,
              runs: [],
              guide: lines.last.guide,
            ));
          }
          read(part, own);
        } else if (part is SvgElement && part.tag == 'textPath') {
          final (:at, values: around, runs: _, guide: _) = lines.last;
          final own = _inherit(part, values);
          lines.add((at: at, values: own, runs: [], guide: part));
          read(part, own);
          lines.add((at: at, values: around, runs: [], guide: null));
        }
      }
    }

    read(element, values);
    final id = newId();
    final children = [
      for (final (:at, :values, :runs, :guide) in lines)
        ?guide == null
            ? _textLine(at, values, runs, matrix, id, trim: !keep)
            : _textOnPath(guide, at, values, runs, matrix, id, trim: !keep),
    ];
    if (children.isEmpty) return null;
    final name = element['inkscape:label'] ?? element['id'];
    if (children.length == 1) {
      final only = _shapes[children.single]!;
      return _add(only.patched({'name': ?name}), parentId);
    }
    return _group(id, name ?? tr('Text'), parentId, children);
  }

  String? _textLine(
    Offset at,
    _Values values,
    List<(String, _Values)> runs,
    Matrix2D matrix,
    String parentId, {
    required bool trim,
  }) {
    final parts = [...runs];
    if (trim) {
      // White space at the edge does not count, and between two parts only
      // once.
      var spaced = true;
      for (final (i, (text, style)) in runs.indexed) {
        final next = spaced ? text.trimLeft() : text;
        parts[i] = (next, style);
        if (next.isNotEmpty) spaced = next.endsWith(' ');
      }
      for (var i = parts.length - 1; i >= 0; i--) {
        final (text, style) = parts[i];
        parts[i] = (text.trimRight(), style);
        if (parts[i].$1.isNotEmpty) break;
      }
    }
    parts.removeWhere((part) => part.$1.isEmpty);
    if (parts.isEmpty) return null;

    final scale = _scaleOf(matrix);
    final anchor = switch (values['text-anchor']) {
      'middle' => 0.5,
      'end' => 1.0,
      _ => 0.0,
    };
    final styles = [
      for (final (text, style) in parts)
        {...defaultTextAttrs, ..._textStyle(style, scale), 'text': text},
    ];
    final paragraph = {
      ...styles.first,
      'type': 'paragraph',
      'textAlign': switch (anchor) {
        0.5 => 'center',
        1.0 => 'right',
        _ => 'left',
      },
      'children': styles,
    }..remove('text');
    final plain = parts.map((part) => part.$1).join();
    final shape = fitText(
      createShape(
        id: newId(),
        tool: EditorTool.text,
        rect: const Rect.fromLTWH(0, 0, 1, 17),
        parent: parent,
        autoWidth: true,
      ).patched({
        'name': plain.length > 40 ? '${plain.substring(0, 40)}…' : plain,
        'content': {
          ...emptyTextContent,
          'children': [
            {
              'type': 'paragraph-set',
              'children': [paragraph],
            },
          ],
        },
      }),
    );
    // SVG puts text on the baseline, Penpot into a box.
    final point = matrix.apply(at);
    final box = shape.selrect;
    final angle = math.atan2(matrix.b, matrix.a) * 180 / math.pi % 360;
    final placed = shape.translated(
      point.dx - box.left - box.width * anchor,
      point.dy - box.top - TextLayout.build(shape).baseline,
    );
    final turned = math.min(angle, 360 - angle) > 1e-6
        ? placed.rotated(angle, point)
        : placed;
    if (_clipping) return _add(turned, parentId);
    // Gradients need the final position.
    final inverse = matrix.inverted();
    final area = Shape.boundsOf(turned.points.map(inverse.apply));
    for (final (i, (_, style)) in parts.indexed) {
      if (!_colorOf(style, 'fill').startsWith('url(')) continue;
      final fill = _paint('fill', style, area, matrix, turned);
      styles[i]['fills'] = [?fill];
    }
    final stroke = _stroke(null, parts.first.$2, area, matrix, turned);
    return _add(
      turned.patched({
        'content': {
          ...emptyTextContent,
          'children': [
            {
              'type': 'paragraph-set',
              'children': [
                {...paragraph, 'fills': styles.first['fills']},
              ],
            },
          ],
        },
        if (stroke != null) 'strokes': [stroke],
      }),
      parentId,
    );
  }

  /// Text on a path becomes a group of single rotated characters. Text in
  /// Penpot only knows straight lines.
  String? _textOnPath(
    SvgElement guide,
    Offset at,
    _Values values,
    List<(String, _Values)> runs,
    Matrix2D matrix,
    String parentId, {
    required bool trim,
  }) {
    final target = _document.byId[svgReference(guide['href'])];
    final outline = target == null ? null : _outline(target);
    if (target == null || outline == null) return null;
    final path = outline
        .map(matrix.multiply(_transformOf(target)).apply)
        .toPath();
    final parts = path.computeMetrics().toList();
    final length = parts.fold(0.0, (sum, part) => sum + part.length);
    if (length == 0) return null;
    final scale = _scaleOf(matrix);

    // First as a straight line, which provides the distances of the characters.
    final id = _textLine(
      Offset.zero,
      {...values, 'text-anchor': 'start'},
      runs,
      Matrix2D(scale, 0, 0, scale, 0, 0),
      parentId,
      trim: trim,
    );
    if (id == null) return null;
    final line = _shapes.remove(id)!;
    final fragments = TextLayout.build(line).fragments.toList();
    if (fragments.isEmpty) return null;
    final width = fragments.last.right - fragments.first.left;
    final start =
        _measure(guide['startOffset'], length / scale) * scale +
        at.dx * scale -
        width *
            switch (values['text-anchor']) {
              'middle' => 0.5,
              'end' => 1.0,
              _ => 0.0,
            };
    Tangent? tangentAt(double offset) {
      if (offset < 0) return null;
      for (final part in parts) {
        if (offset <= part.length) return part.getTangentForOffset(offset);
        offset -= part.length;
      }
      return null;
    }

    final spans = [
      for (final paragraph in asJsonList(
        asJsonList(asJson(line.json['content'])!['children'])[0]['children'],
      ))
        ...asJsonList(paragraph['children']),
    ];
    final group = newId();
    final letters = <String>[];
    for (final (i, fragment) in fragments.indexed) {
      final signs = fragment.letters;
      for (final (j, (text: letter, :left)) in signs.indexed) {
        final right = j + 1 < signs.length ? signs[j + 1].left : fragment.right;
        final middle = (left + right) / 2 - fragments.first.left;
        final tangent = tangentAt(start + middle);
        // SVG does not show what goes beyond the end.
        if (letter.trim().isEmpty || tangent == null) continue;
        final span = {...spans[i], 'text': letter};
        final shape = fitText(
          line.patched({
            'id': newId(),
            'name': letter,
            'content': {
              ...emptyTextContent,
              'children': [
                {
                  'type': 'paragraph-set',
                  'children': [
                    {
                      ...span,
                      'type': 'paragraph',
                      'textAlign': 'left',
                      'children': [span],
                    }..remove('text'),
                  ],
                },
              ],
            },
          }),
        );
        final way = tangent.vector / tangent.vector.distance;
        final point =
            tangent.position + Offset(-way.dy, way.dx) * (at.dy * scale);
        final box = shape.selrect;
        letters.add(
          _add(
            shape
                .translated(
                  point.dx - box.left - (right - left) / 2,
                  point.dy - box.top - TextLayout.build(shape).baseline,
                )
                .rotated(
                  math.atan2(way.dy, way.dx) * 180 / math.pi % 360,
                  point,
                ),
            group,
          ),
        );
      }
    }
    return letters.isEmpty ? null : _group(group, line.name, parentId, letters);
  }

  Json _textStyle(_Values values, double scale) {
    final size = _fontSize(values);
    final families = [
      for (final name in (values['font-family'] ?? '').split(','))
        name.replaceAll(RegExp(r'''["']'''), '').trim(),
    ]..removeWhere((name) => name.isEmpty || _generic.contains(name));
    final weight = switch (values['font-weight']) {
      'bold' || 'bolder' => 700.0,
      'lighter' => 300.0,
      final value => svgLength(value) ?? 400,
    };
    final slanted = const {
      'italic',
      'oblique',
    }.contains(values['font-style']?.split(' ').first);
    Json? font;
    for (final name in families) {
      font ??= nearestFont(fonts, name, weight: weight, italic: slanted);
    }
    if (font == null && families.isNotEmpty) {
      _skipped.add(tr('font “{0}”', [families.first]));
    }
    final decoration = values['text-decoration'] ?? '';
    // Gradients are added once the text has its place.
    final wanted = _colorOf(values, 'fill');
    final fill = _clipping || wanted.startsWith('url(') ? 'black' : wanted;
    final color = parseCssColor(fill) ?? (hex: '#000000', opacity: 1.0);
    return {
      ...font ??
          nearestFont(
            const [sourceSans],
            sourceSans.family,
            weight: weight,
            italic: slanted,
          )!,
      'fontSize': textNumber(size * scale),
      'letterSpacing': textNumber(
        (svgLength(values['letter-spacing'], fontSize: size) ?? 0) * scale,
      ),
      'textDecoration': decoration.contains('underline')
          ? 'underline'
          : decoration.contains('line-through')
          ? 'line-through'
          : 'none',
      'textTransform': values['text-transform'] ?? 'none',
      'fills': fill == 'none'
          ? <Json>[]
          : [
              {
                'fillColor': color.hex,
                'fillOpacity': color.opacity * _opacity(values['fill-opacity']),
              },
            ],
    };
  }
}

/// First value of a list, several of them move single characters.
double _first(String? value, double whole, [double fontSize = 16]) =>
    svgLength(
      value?.trim().split(RegExp(r'[\s,]+')).first,
      whole: whole,
      fontSize: fontSize,
    ) ??
    0;

const Set<String> _generic = {
  'serif', 'sans-serif', 'monospace', 'cursive', 'fantasy', //
  'system-ui', 'inherit',
};
