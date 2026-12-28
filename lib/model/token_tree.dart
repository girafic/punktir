import 'tokens.dart';

/// Node in the tree that the dots in token names form: a token, a group, or
/// both under the same name.
class TokenNode {
  TokenNode._(this.path);

  /// The tree of [tokens]. On every level, single tokens come before groups,
  /// both by name, as in Penpot's `token_tree.cljs`.
  static List<TokenNode> treeOf(Iterable<DesignToken> tokens) {
    final root = TokenNode._('');
    final nodes = <String, TokenNode>{};
    for (final token in tokens) {
      var node = root;
      var path = '';
      for (final part in token.name.split('.')) {
        path = path.isEmpty ? part : '$path.$part';
        final parent = node;
        node = nodes.putIfAbsent(path, () {
          final child = TokenNode._(path);
          parent.children.add(child);
          return child;
        });
      }
      node.token = token;
    }
    root._sort();
    return root.children;
  }

  /// Whether the token [name] is in the group [path], or is called like it.
  static bool contains(String path, String name) =>
      name == path || name.startsWith('$path.');

  /// Name of the token [name] when the last part of the group [path] is called
  /// [part] instead. [part] can have dots, then there are more groups.
  static String renamed(String path, String part, String name) {
    final above = path.lastIndexOf('.') + 1;
    return path.substring(0, above) + part + name.substring(path.length);
  }

  final String path;
  final List<TokenNode> children = [];
  DesignToken? token;

  /// Last part of the path.
  String get name => path.substring(path.lastIndexOf('.') + 1);

  bool get isGroup => children.isNotEmpty;

  void _sort() {
    children.sort((a, b) {
      if (a.isGroup != b.isGroup) return a.isGroup ? 1 : -1;
      return compareNaturally(a.name, b.name);
    });
    for (final child in children) {
      child._sort();
    }
  }
}

final RegExp _chunks = RegExp(r'\d+|\D+');

/// Order in which numbers count as numbers: `space-2` comes before `space-10`.
int compareNaturally(String a, String b) {
  final left = _chunks.allMatches(a.toLowerCase()).toList();
  final right = _chunks.allMatches(b.toLowerCase()).toList();
  for (var i = 0; i < left.length && i < right.length; i++) {
    final (one, other) = (left[i][0]!, right[i][0]!);
    final (first, second) = (BigInt.tryParse(one), BigInt.tryParse(other));
    final order = first != null && second != null
        ? first.compareTo(second)
        : one.compareTo(other);
    if (order != 0) return order;
  }
  final order = left.length.compareTo(right.length);
  return order != 0 ? order : a.compareTo(b);
}
