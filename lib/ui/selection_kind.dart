import '../model/shape.dart';

/// What is selected, for the headings of the design tab.
enum SelectionKind {
  single,
  group,
  several;

  static SelectionKind of(List<Shape> shapes) => shapes.length > 1
      ? several
      : shapes.firstOrNull?.type == ShapeType.group
      ? group
      : single;
}
