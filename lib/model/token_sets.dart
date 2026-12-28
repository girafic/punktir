/// A set or a group in the tree of sets. A slash in the name of a set separates
/// the groups it is in, `get-set-tree` in Penpot.
class SetNode {
  const SetNode._(this.path, this.children, {required this.isGroup});

  /// Name of the set or path of the group.
  final String path;
  final List<SetNode> children;
  final bool isGroup;

  String get name => path.split('/').last;

  /// Path of the group around it, empty at the top.
  String get parent => parentOf(path);

  static String parentOf(String path) {
    final cut = path.lastIndexOf('/');
    return cut < 0 ? '' : path.substring(0, cut);
  }

  /// The sets in it, in the order in which they apply.
  Iterable<String> get sets =>
      isGroup ? children.expand((child) => child.sets) : [path];

  /// A group is where its first set is, the others follow it there.
  static List<SetNode> treeOf(Iterable<String> names, [String above = '']) {
    final prefix = above.isEmpty ? '' : '$above/';
    final groups = <String, List<String>>{};
    final here = <(String, bool)>[];
    for (final name in names) {
      final cut = name.indexOf('/', prefix.length);
      if (cut < 0) {
        here.add((name, false));
        continue;
      }
      final group = name.substring(0, cut);
      groups
          .putIfAbsent(group, () {
            here.add((group, true));
            return [];
          })
          .add(name);
    }
    return [
      for (final (path, isGroup) in here)
        SetNode._(
          path,
          isGroup ? treeOf(groups[path]!, path) : const [],
          isGroup: isGroup,
        ),
    ];
  }

  static SetNode? find(List<SetNode> tree, String path, {required bool group}) {
    for (final node in tree) {
      if (node.path == path && node.isGroup == group) return node;
      if (node.isGroup && path.startsWith('${node.path}/')) {
        return find(node.children, path, group: group);
      }
    }
    return null;
  }
}
