import 'package:punktir/model/token_sets.dart';
import 'package:punktir/model/tokens.dart';

/// [library] with [set] at position [to] among the others.
TokenLibrary movedSet(TokenLibrary library, String set, int to) {
  final others = [
    for (final other in library.sets)
      if (other.name != set) other.name,
  ];
  SetNode find(String name) =>
      SetNode.find(library.setTree, name, group: false)!;
  return library.withMovedSets(
    find(set),
    SetNode.parentOf(set),
    to < others.length ? find(others[to]) : null,
  );
}
