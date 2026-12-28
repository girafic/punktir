import '../model/document.dart';
import '../model/shape.dart';
import '../model/tokens.dart';
import 'token_apply.dart';

/// Which tokens are attached to the selection, counted once for all of them.
class TokenUsage {
  TokenUsage(PenpotPage? page, Iterable<Shape> shapes) {
    if (page == null) return;
    for (final shape in shapes) {
      final possible = tokenAttrsOf(page, shape);
      if (possible.contains('strokeWidth')) possible.addAll(strokeSides);
      for (final attr in possible) {
        _possible[attr] = (_possible[attr] ?? 0) + 1;
      }
      final applied = appliedTokens(shape);
      final whole = applied['strokeWidth'];
      for (final MapEntry(key: attr, value: name) in {
        ...applied,
        if (whole != null)
          for (final side in strokeSides) side: whole,
      }.entries) {
        if (!possible.contains(attr)) continue;
        final attrs = _attached[name] ??= {};
        attrs[attr] = (attrs[attr] ?? 0) + 1;
      }
    }
  }

  final Map<String, int> _possible = {};
  final Map<String, Map<String, int>> _attached = {};

  /// Attributes that a token can have an effect on.
  Set<String> get possible => _possible.keys.toSet();

  bool get isEmpty => _possible.isEmpty;

  bool fits(Set<String> attrs) => attrs.any(_possible.containsKey);

  /// Whether [name] is attached to [attrs]: `true` on all shapes that have
  /// them, `false` nowhere, otherwise `null`.
  bool? isOn(String name, Set<String> attrs) {
    final attached = _attached[name];
    if (attached == null) return false;
    var some = false;
    var all = true;
    for (final attr in attrs) {
      final eligible = _possible[attr] ?? 0;
      final count = attached[attr] ?? 0;
      if (count > 0) some = true;
      if (count < eligible) all = false;
    }
    return some ? (all ? true : null) : false;
  }

  /// All attributes that tokens of [type] can be attached to.
  static Set<String> attrsOf(TokenType type) => {
    for (final target in targetsOf(type)) ...[
      ...target.attrs,
      if (target == TokenTarget.strokeWidth) ...strokeSides,
    ],
  };
}
