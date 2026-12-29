/// Longer HTML is not worth looking through, Penpot does not do it either.
const int maxClipboardHtml = 1000000;

/// The words of [html] from the clipboard, one line per paragraph. `null` if
/// there are none.
///
/// Like `html->fragment` in Penpot, which takes only the words and paragraphs
/// from other programs: blocks and line breaks begin a new paragraph, cells of a
/// table are separated by tabs, spaces collapse, and what a browser would not
/// show is left out.
String? textOfHtml(String html) {
  if (html.isEmpty || html.length >= maxClipboardHtml) return null;
  final builder = _Paragraphs();
  _walk(builder, _parse(html), isPre: false);
  builder.softBreak();
  final lines = [
    for (final line in builder.lines)
      line.trim().isEmpty ? '' : line.replaceAll('\u00A0', ' '),
  ];
  final first = lines.indexWhere((line) => line.isNotEmpty);
  if (first < 0) return null;
  final last = lines.lastIndexWhere((line) => line.isNotEmpty);
  return [
    for (var i = first; i <= last; i++)
      // At most one empty line in a row.
      if (lines[i].isNotEmpty || lines[i - 1].isNotEmpty) lines[i],
  ].join('\n');
}

const Set<String> _blocks = {
  'address', 'article', 'aside', 'blockquote', 'caption', 'dd', 'details', //
  'div', 'dl', 'dt', 'fieldset', 'figcaption', 'figure', 'footer', 'form',
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'hr', 'li', 'main', 'nav',
  'ol', 'p', 'pre', 'section', 'summary', 'table', 'tbody', 'tfoot', 'thead',
  'tr', 'ul',
};

/// The text of these is read, any other element is left out with its content.
/// `o:p` is what Word marks its empty lines with.
const Set<String> _allowed = {
  ..._blocks,
  'html', 'body', 'a', 'abbr', 'b', 'bdi', 'bdo', 'big', 'br', 'center', //
  'cite', 'code', 'data', 'del', 'dfn', 'em', 'font', 'i', 'ins', 'kbd',
  'label', 'mark', 'o:p', 'q', 's', 'samp', 'small', 'span', 'strike',
  'strong', 'sub', 'sup', 'td', 'th', 'time', 'tt', 'u', 'var', 'wbr',
};

const Set<String> _cells = {'td', 'th'};

/// Between their parts there are only spaces that do not count.
const Set<String> _frames = {'table', 'thead', 'tbody', 'tfoot', 'tr'};

void _walk(_Paragraphs to, _Element element, {required bool isPre}) {
  for (final (index, node) in element.children.indexed) {
    if (node is! _Element) {
      if (_frames.contains(element.tag) && '$node'.trim().isEmpty) continue;
      isPre ? to.addLines('$node') : to.addWords('$node');
      continue;
    }
    final tag = node.tag;
    if (!_allowed.contains(tag)) continue;
    final display = node.style('display');
    if (display == 'none') continue;
    if (tag == 'br') {
      to.close();
      continue;
    }
    final space = node.style('white-space');
    final isBlock = display == null
        ? _blocks.contains(tag)
        : _blockDisplay.hasMatch(display);
    if (isBlock) to.softBreak();
    if (_cells.contains(tag) &&
        element.children.take(index).any((node) => node is _Element)) {
      to.addTab();
    }
    _walk(
      to,
      node,
      isPre: space == null ? isPre || tag == 'pre' : space.startsWith('pre'),
    );
    if (isBlock) to.softBreak();
  }
}

final RegExp _blockDisplay = RegExp('^(block|list-item|table|flex|grid)');

class _Paragraphs {
  final List<String> lines = [];
  final StringBuffer _line = StringBuffer();

  /// A space would be left out here: at the start or after another one.
  bool _hasSpace = true;

  /// Whether the end of the line comes from text that keeps its spaces.
  bool _isExact = false;

  static final RegExp _spaces = RegExp('[ \t\n\r\f]+');

  void addWords(String text) {
    var words = text.replaceAll(_spaces, ' ');
    if (_hasSpace && words.startsWith(' ')) words = words.substring(1);
    if (words.isEmpty) return;
    _line.write(words);
    _hasSpace = words.endsWith(' ');
    _isExact = false;
  }

  void addLines(String text) {
    for (final (index, line)
        in text.replaceAll('\r', '').split('\n').indexed) {
      if (index > 0) close();
      if (line.isNotEmpty) {
        _line.write(line);
        _isExact = true;
      }
      _hasSpace = false;
    }
  }

  void addTab() {
    _line.write('\t');
    _hasSpace = true;
    _isExact = true;
  }

  void close() {
    final line = '$_line';
    lines.add(
      !_isExact && line.endsWith(' ')
          ? line.substring(0, line.length - 1)
          : line,
    );
    _line.clear();
    _hasSpace = true;
    _isExact = false;
  }

  /// Ends the paragraph, unless nothing is in it yet.
  void softBreak() {
    if (_line.isNotEmpty) close();
  }
}

// --- Reading HTML -------------------------------------------------------------

class _Element {
  _Element(this.tag, [this._style = '']);

  final String tag;
  final String _style;

  /// Text or other elements.
  final List<Object> children = [];

  /// The value of [property] in the `style` attribute, in lower case.
  String? style(String property) {
    String? value;
    for (final part in _style.split(';')) {
      final colon = part.indexOf(':');
      if (colon < 0) continue;
      if (part.substring(0, colon).trim().toLowerCase() == property) {
        value = part
            .substring(colon + 1)
            .replaceAll('!important', '')
            .trim()
            .toLowerCase();
      }
    }
    return value == null || value.isEmpty ? null : value;
  }
}

/// These have no content.
const Set<String> _void = {
  'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', //
  'meta', 'param', 'source', 'track', 'wbr',
};

/// Between these tags there are no others.
const Set<String> _raw = {
  'script', 'style', 'textarea', 'title', 'xmp', 'iframe', 'noembed', //
  'noframes', 'noscript',
};

/// The first tag ends one of the others that is still open.
const Map<String, Set<String>> _ends = {
  'li': {'li'},
  'dt': {'dt', 'dd'},
  'dd': {'dt', 'dd'},
  'tr': {'tr'},
  'td': {'td', 'th'},
  'th': {'td', 'th'},
  'tbody': {'thead', 'tbody'},
  'tfoot': {'thead', 'tbody'},
  'body': {'head'},
};

/// The search for an element that is still open stops here.
const Set<String> _scopes = {'table', 'ul', 'ol', 'dl', 'body', 'html'};

final RegExp _tag = RegExp(
  '<!--[^]*?(?:-->|\$)'
  '|<[!?][^>]*>'
  r'|<(/?)([a-zA-Z][^\s/>]*)'
  '((?:"[^"]*"|\'[^\']*\'|[^\'">])*)>',
);

final RegExp _styleOf = RegExp(
  '(?:^|[\\s"\'/])style\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s"\'>]+))',
  caseSensitive: false,
);

/// Reads as much of HTML as programs put on the clipboard. Unlike in a browser,
/// elements that overlap are not mended.
_Element _parse(String html) {
  final lower = html.toLowerCase();
  final root = _Element('html');
  final open = [root];
  void text(int from, int to) {
    if (to > from) open.last.children.add(_unescape(html.substring(from, to)));
  }

  void end(bool Function(String tag) isIt, {bool isAnywhere = false}) {
    for (var i = open.length - 1; i > 0; i--) {
      if (isIt(open[i].tag)) return open.removeRange(i, open.length);
      if (!isAnywhere && _scopes.contains(open[i].tag)) return;
    }
  }

  var at = 0;
  while (true) {
    final match = _tag.allMatches(html, at).firstOrNull;
    if (match == null) {
      text(at, html.length);
      return root;
    }
    text(at, match.start);
    at = match.end;
    final tag = match[2]?.toLowerCase();
    if (tag == null) continue;
    if (match[1] == '/') {
      end((open) => open == tag, isAnywhere: true);
      continue;
    }
    if (_blocks.contains(tag)) end((open) => open == 'p');
    if (_ends[tag] case final others?) end(others.contains);
    final attributes = match[3]!;
    final style = _styleOf.firstMatch(attributes);
    final element = _Element(
      tag,
      _unescape(style?[1] ?? style?[2] ?? style?[3] ?? ''),
    );
    open.last.children.add(element);
    if (_raw.contains(tag)) {
      final close = lower.indexOf('</$tag', at);
      at = close < 0 ? html.length : close;
    } else if (!_void.contains(tag)) {
      open.add(element);
    }
  }
}

final RegExp _entity = RegExp(
  '&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*);',
);

String _unescape(String text) => text.replaceAllMapped(_entity, (match) {
  final name = match[1]!;
  if (!name.startsWith('#')) return _names[name] ?? match[0]!;
  final code = name[1] == 'x' || name[1] == 'X'
      ? int.tryParse(name.substring(2), radix: 16)
      : int.tryParse(name.substring(1));
  final isValid =
      code != null &&
      code > 0 &&
      code <= 0x10FFFF &&
      (code < 0xD800 || code > 0xDFFF);
  return isValid ? String.fromCharCode(code) : '\uFFFD';
});

/// Programs write nearly everything directly. These are the exceptions.
const Map<String, String> _names = {
  'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", //
  'nbsp': '\u00A0', 'ensp': '\u2002', 'emsp': '\u2003', 'thinsp': '\u2009',
  'shy': '\u00AD', 'zwnj': '\u200C', 'zwj': '\u200D',
  'copy': '©', 'reg': '®', 'trade': '™', 'hellip': '…', 'mdash': '—',
  'ndash': '–', 'lsquo': '‘', 'rsquo': '’', 'sbquo': '‚', 'ldquo': '“',
  'rdquo': '”', 'bdquo': '„', 'laquo': '«', 'raquo': '»', 'lsaquo': '‹',
  'rsaquo': '›', 'bull': '•', 'middot': '·', 'euro': '€', 'pound': '£',
  'yen': '¥', 'cent': '¢', 'sect': '§', 'para': '¶', 'deg': '°',
  'plusmn': '±', 'times': '×', 'divide': '÷', 'frac12': '½', 'frac14': '¼',
  'frac34': '¾', 'iexcl': '¡', 'iquest': '¿', 'auml': 'ä', 'ouml': 'ö',
  'uuml': 'ü', 'Auml': 'Ä', 'Ouml': 'Ö', 'Uuml': 'Ü', 'szlig': 'ß',
  'eacute': 'é', 'egrave': 'è', 'ecirc': 'ê', 'agrave': 'à', 'aacute': 'á',
  'acirc': 'â', 'ccedil': 'ç', 'ntilde': 'ñ', 'oacute': 'ó', 'ocirc': 'ô',
  'uacute': 'ú', 'iacute': 'í', 'aring': 'å', 'aelig': 'æ', 'oslash': 'ø',
  'larr': '←', 'uarr': '↑', 'rarr': '→', 'darr': '↓',
};
