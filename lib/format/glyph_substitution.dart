import 'dart:typed_data';

import '../pdf/true_type.dart';

/// Glyph in a text that has been set.
class PlacedGlyph {
  const PlacedGlyph(this.glyph, this.at);

  final int glyph;

  /// Number of the character in the text that it shows, for a ligature the
  /// first one.
  final int at;

  PlacedGlyph _as(int glyph) => PlacedGlyph(glyph, at);
}

/// Exchanges glyphs as the font specifies in `GSUB`: “f” and “i” for a
/// ligature, or a letter for the form that fits its neighbors. The canvas does
/// this on its own, but does not tell what it has exchanged.
class GlyphSubstitution {
  GlyphSubstitution(this.font) : _data = ByteData.sublistView(font.bytes);

  final TrueTypeFont font;
  final ByteData _data;
  final Map<(String, bool), List<int>> _known = {};

  /// What applies without asking for it, as in HarfBuzz.
  static const Set<String> _features = {
    'ccmp', 'locl', 'rlig', 'calt', 'clig', 'rclt', 'liga', //
  };

  late final int? _start = font.table('GSUB')?.offset;
  late final int _lookups = _start! + _u16(_start! + 8);

  int _u16(int at) => _data.getUint16(at);

  /// [script] is the tag of the script, for example `latn`. With letter
  /// spacing, Skia leaves out the common ligatures, [ligatures] is false then.
  List<PlacedGlyph> apply(
    List<PlacedGlyph> glyphs, {
    required String script,
    bool ligatures = true,
  }) {
    if (_start == null) return glyphs;
    final lookups = _known[(script, ligatures)] ??= _lookupsFor(
      script,
      ligatures,
    );
    final result = [...glyphs];
    for (final lookup in lookups) {
      var i = 0;
      while (i < result.length) {
        i = _applyAt(lookup, result, i, 0) ?? i + 1;
      }
    }
    return result;
  }

  // --- Directory ------------------------------------------------------------

  /// Rules in the order in which they run.
  List<int> _lookupsFor(String script, bool ligatures) {
    final start = _start!;
    final scripts = start + _u16(start + 4);
    final features = start + _u16(start + 6);
    final found = <int>{};
    void add(int index) {
      final feature = features + _u16(features + 2 + index * 6 + 4);
      for (var i = 0; i < _u16(feature + 2); i++) {
        found.add(_u16(feature + 4 + i * 2));
      }
    }

    int? table;
    for (final tag in [script, 'DFLT', 'dflt', 'latn']) {
      if (table != null) break;
      for (var i = 0; i < _u16(scripts); i++) {
        final record = scripts + 2 + i * 6;
        if (_tagAt(record) == tag) table = scripts + _u16(record + 4);
      }
    }
    if (table == null || _u16(table) == 0) return const [];
    final language = table + _u16(table);
    if (_u16(language + 2) case final needed when needed != 0xFFFF) add(needed);
    for (var i = 0; i < _u16(language + 4); i++) {
      final index = _u16(language + 6 + i * 2);
      final tag = _tagAt(features + 2 + index * 6);
      if (_features.contains(tag) && (ligatures || tag != 'liga')) add(index);
    }
    return found.toList()..sort();
  }

  String _tagAt(int at) => String.fromCharCodes(font.bytes, at, at + 4);

  /// Position of [glyph] in a list of glyphs, -1 if it is missing.
  int _indexIn(int coverage, int glyph) {
    final ranges = _u16(coverage) == 2;
    final size = ranges ? 6 : 2;
    var low = 0;
    var high = _u16(coverage + 2) - 1;
    while (low <= high) {
      final middle = (low + high) ~/ 2;
      final at = coverage + 4 + middle * size;
      final first = _u16(at);
      final last = ranges ? _u16(at + 2) : first;
      if (glyph < first) {
        high = middle - 1;
      } else if (glyph > last) {
        low = middle + 1;
      } else {
        return ranges ? _u16(at + 4) + glyph - first : middle;
      }
    }
    return -1;
  }

  int _classIn(int classes, int glyph) {
    if (_u16(classes) == 1) {
      final index = glyph - _u16(classes + 2);
      return index >= 0 && index < _u16(classes + 4)
          ? _u16(classes + 6 + index * 2)
          : 0;
    }
    for (var i = 0; i < _u16(classes + 2); i++) {
      final at = classes + 4 + i * 6;
      if (glyph >= _u16(at) && glyph <= _u16(at + 2)) return _u16(at + 4);
    }
    return 0;
  }

  // --- Rules ----------------------------------------------------------------

  /// Applies a rule at position [i]. Returns where to continue afterwards,
  /// `null` if it does not match there.
  int? _applyAt(int lookup, List<PlacedGlyph> glyphs, int i, int depth) {
    if (depth > 6 || lookup >= _u16(_lookups)) return null;
    final table = _lookups + _u16(_lookups + 2 + lookup * 2);
    // Only for characters that attach to others. There are none here.
    if (_u16(table + 2) & 2 != 0) return null;
    for (var s = 0; s < _u16(table + 4); s++) {
      var at = table + _u16(table + 6 + s * 2);
      var type = _u16(table);
      if (type == 7) {
        type = _u16(at + 2);
        at += _data.getUint32(at + 4);
      }
      final next = switch (type) {
        1 => _single(at, glyphs, i),
        2 => _multiple(at, glyphs, i),
        4 => _ligature(at, glyphs, i),
        5 => _context(at, glyphs, i, depth, chained: false),
        6 => _context(at, glyphs, i, depth, chained: true),
        _ => null,
      };
      if (next != null) return next;
    }
    return null;
  }

  int? _single(int at, List<PlacedGlyph> glyphs, int i) {
    final glyph = glyphs[i].glyph;
    final index = _indexIn(at + _u16(at + 2), glyph);
    if (index < 0) return null;
    glyphs[i] = glyphs[i]._as(
      _u16(at) == 1
          ? (glyph + _u16(at + 4)) & 0xFFFF
          : _u16(at + 6 + index * 2),
    );
    return i + 1;
  }

  int? _multiple(int at, List<PlacedGlyph> glyphs, int i) {
    final old = glyphs[i];
    final index = _indexIn(at + _u16(at + 2), old.glyph);
    if (index < 0) return null;
    final list = at + _u16(at + 6 + index * 2);
    final count = _u16(list);
    final parts = [
      for (var part = 0; part < count; part++)
        PlacedGlyph(_u16(list + 2 + part * 2), old.at),
    ];
    glyphs.replaceRange(i, i + 1, parts);
    return i + count;
  }

  int? _ligature(int at, List<PlacedGlyph> glyphs, int i) {
    final index = _indexIn(at + _u16(at + 2), glyphs[i].glyph);
    if (index < 0) return null;
    final set = at + _u16(at + 6 + index * 2);
    for (var k = 0; k < _u16(set); k++) {
      final rule = set + _u16(set + 2 + k * 2);
      final count = _u16(rule + 2);
      if (!_matches(glyphs, i + 1, count - 1, rule + 4, (value, glyph) {
        return value == glyph;
      })) {
        continue;
      }
      glyphs.replaceRange(i, i + count, [glyphs[i]._as(_u16(rule))]);
      return i + 1;
    }
    return null;
  }

  /// Whether the [count] glyphs from [from] on match the values from [values]
  /// on. With [step] -1 it goes backwards.
  bool _matches(
    List<PlacedGlyph> glyphs,
    int from,
    int count,
    int values,
    bool Function(int value, int glyph) fits, [
    int step = 1,
  ]) {
    for (var i = 0; i < count; i++) {
      final index = from + i * step;
      if (index < 0 || index >= glyphs.length) return false;
      if (!fits(_u16(values + i * 2), glyphs[index].glyph)) return false;
    }
    return true;
  }

  /// Other rules that only apply between certain neighbors.
  int? _context(
    int at,
    List<PlacedGlyph> glyphs,
    int i,
    int depth, {
    required bool chained,
  }) {
    final format = _u16(at);
    bool covers(int value, int glyph) => _indexIn(at + value, glyph) >= 0;

    // Reads a rule: before, the glyphs themselves, after and what to do. Except
    // in format 3, the first glyph is not included, it matches already.
    int? run(
      int rule,
      int skipped,
      bool Function(int value, int glyph) before,
      bool Function(int value, int glyph) input,
      bool Function(int value, int glyph) after,
    ) {
      var next = rule;
      if (chained) {
        final count = _u16(next);
        if (!_matches(glyphs, i - 1, count, next + 2, before, -1)) return null;
        next += 2 + count * 2;
      }
      final count = _u16(next);
      // Without a lookahead, the number of steps comes right after the first
      // number.
      final list = next + (chained ? 2 : 4);
      if (!_matches(glyphs, i + skipped, count - skipped, list, input)) {
        return null;
      }
      final behind = list + (count - skipped) * 2;
      if (!chained) {
        return _follow(behind, _u16(next + 2), glyphs, i, count, depth);
      }
      final ahead = _u16(behind);
      if (!_matches(glyphs, i + count, ahead, behind + 2, after)) return null;
      final steps = behind + 2 + ahead * 2;
      return _follow(steps + 2, _u16(steps), glyphs, i, count, depth);
    }

    if (format == 3) return run(at + 2, 0, covers, covers, covers);
    final index = _indexIn(at + _u16(at + 2), glyphs[i].glyph);
    if (index < 0) return null;
    bool same(int value, int glyph) => value == glyph;
    bool Function(int, int) inClass(int offset) =>
        (value, glyph) => _classIn(at + _u16(at + offset), glyph) == value;
    final byClass = format == 2;
    final int sets;
    final int chosen;
    if (byClass) {
      sets = at + (chained ? 10 : 6);
      chosen = _classIn(at + _u16(at + (chained ? 6 : 4)), glyphs[i].glyph);
    } else {
      sets = at + 4;
      chosen = index;
    }
    if (chosen >= _u16(sets)) return null;
    final offset = _u16(sets + 2 + chosen * 2);
    if (offset == 0) return null;
    final set = at + offset;
    for (var k = 0; k < _u16(set); k++) {
      final next = run(
        set + _u16(set + 2 + k * 2),
        1,
        byClass ? inClass(4) : same,
        byClass ? inClass(chained ? 6 : 4) : same,
        byClass ? inClass(8) : same,
      );
      if (next != null) return next;
    }
    return null;
  }

  /// Runs [count] steps from [steps] on the [length] glyphs from [i].
  int _follow(
    int steps,
    int count,
    List<PlacedGlyph> glyphs,
    int i,
    int length,
    int depth,
  ) {
    var end = i + length;
    for (var step = 0; step < count; step++) {
      final index = i + _u16(steps + step * 4);
      if (index >= end) continue;
      final before = glyphs.length;
      _applyAt(_u16(steps + step * 4 + 2), glyphs, index, depth + 1);
      end += glyphs.length - before;
    }
    return end > i ? end : i + 1;
  }
}
