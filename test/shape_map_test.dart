import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:punktir/format/json_utils.dart';
import 'package:punktir/model/document.dart';
import 'package:punktir/model/shape.dart';
import 'package:punktir/model/shape_map.dart';

Shape _shape(String id, {bool isMain = false}) => Shape({
  'id': id,
  'type': 'rect',
  'name': id,
  if (isMain) 'mainInstance': true,
});

void main() {
  test('behaves like a copied map', () {
    final random = Random(7);
    var plain = {for (var i = 0; i < 400; i++) '$i': _shape('$i')};
    var shared = ShapeMap(plain);
    final past = [(plain, shared)];
    for (var step = 0; step < 300; step++) {
      final changed = {
        for (var i = 0; i < random.nextInt(6); i++)
          if ('${random.nextInt(450)}' case final id)
            id: _shape(id, isMain: random.nextInt(4) == 0),
      };
      final removed = {
        for (var i = 0; i < random.nextInt(4); i++) '${random.nextInt(450)}',
      };
      plain = {...plain, ...changed}
        ..removeWhere((id, _) => removed.contains(id));
      shared = shared.replaced(changed, removed);
      past.add((plain, shared));

      expect(shared.length, plain.length);
      expect(shared.keys.toSet(), plain.keys.toSet());
      expect(shared.values.toSet(), plain.values.toSet());
      for (final id in ['${random.nextInt(450)}', ...changed.keys]) {
        expect(shared[id], same(plain[id]));
        expect(shared.containsKey(id), plain.containsKey(id));
      }
      expect(
        shared.having(ShapeTrait.mainComponent).toSet(),
        plain.values.where((s) => s.isMainComponent).toSet(),
      );
      // Against older states too, in both directions.
      final (oldPlain, oldShared) = past[random.nextInt(past.length)];
      for (final (a, b, plainA, plainB) in [
        (shared, oldShared, plain, oldPlain),
        (oldShared, shared, oldPlain, plain),
      ]) {
        final expected = [
          for (final MapEntry(:key, :value) in plainA.entries)
            if (!identical(plainB[key], value)) key,
        ];
        final found = [for (final shape in a.changedSince(b)) shape.id];
        expect(found.toSet(), expected.toSet());
        expect(found.length, expected.length);
      }
    }
  });

  test('what moves as a whole is only moved when asked for', () {
    Shape at(String id, double x, {String? parent, List<String>? shapes}) =>
        Shape({
          'id': id,
          'type': shapes == null ? 'rect' : 'frame',
          'name': id,
          'parentId': parent ?? kRootId,
          'mainInstance': id == 'c',
          'shapes': ?shapes,
          'selrect': {'x': x, 'y': 0, 'width': 10, 'height': 10},
        });
    var page = PenpotPage(
      fileId: 'f',
      meta: const {'id': 'p'},
      objects: {
        kRootId: at(kRootId, 0, shapes: ['a', 'b']),
        'a': at('a', 0, shapes: ['c', 'd']),
        'b': at('b', 100),
        'c': at('c', 1, parent: 'a'),
        'd': at('d', 2, parent: 'a'),
      },
    );
    // Once directly on the base, once with changes to it.
    for (var round = 0; round < 2; round++) {
      final glide = PageGlide(page, ['a']);
      expect(glide.ids, {'a', 'c', 'd'});
      final first = glide.by(const Offset(5, 0));
      final second = glide.by(const Offset(7, 1));
      final place = page['c']!.selrect.topLeft;

      expect(second['c']!.selrect.topLeft, place + const Offset(7, 1));
      expect(second['c'], same(second['c']));
      expect(second['b'], same(page['b']));
      expect(second['none'], isNull);
      expect(second.objects.length, page.objects.length);
      expect(second.objects.keys, page.objects.keys);
      expect(second.objects.containsKey('d'), isTrue);
      expect(
        [for (final shape in second.objects.values) shape.selrect.left],
        [
          for (final shape in page.objects.values)
            shape.selrect.left + (glide.ids.contains(shape.id) ? 7 : 0),
        ],
      );
      expect(second.objects.having(ShapeTrait.mainComponent), [second['c']]);
      expect(second.objects.entries.map((e) => e.value), second.objects.values);

      // What is known without a comparison, and what one finds.
      expect(first.glideSince(page)?.way, const Offset(5, 0));
      expect(second.glideSince(first)?.way, const Offset(2, 1));
      expect(page.glideSince(second)?.way, const Offset(-7, -1));
      expect(page.glideSince(page), isNull);
      for (final (now, was) in [
        (first, page),
        (page, first),
        (second, first),
      ]) {
        expect(
          {for (final shape in now.changedSince(was)) shape.id},
          {'a', 'c', 'd'},
        );
      }
      expect(second.revisionOf('a'), isNot(first.revisionOf('a')));
      expect(second.revisionOf('b'), page.revisionOf('b'));

      // Worked out, it is the same, and one knows it without a comparison.
      final settled = page.withShapes({
        for (final id in glide.ids) id: page[id]!.translated(7, 1),
      });
      expect(settled.glideSince(page), isNull);
      final known = glide.recognized(settled, const Offset(7, 1));
      expect(known.objects, same(settled.objects));
      expect(known.glideSince(second)?.way, Offset.zero);
      expect(page.glideSince(known)?.way, const Offset(-7, -1));
      for (final other in [
        glide.recognized(settled, const Offset(7, 2)),
        glide.recognized(
          settled.withShapes({'b': page['b']!.translated(7, 1)}),
          const Offset(7, 1),
        ),
        glide.recognized(
          page.withShapes({'a': page['a']!.translated(7, 1)}),
          const Offset(7, 1),
        ),
      ]) {
        expect(other.glideSince(page), isNull);
      }

      // Moved once more, nothing in between has to be worked out.
      expect(second.glidedOn(['b'], const Offset(1, 1)), isNull);
      expect(page.glidedOn(['a'], const Offset(1, 1)), isNull);
      final further = second.glidedOn(['a'], const Offset(1, 1))!;
      final again = PageGlide(second, ['a']);
      expect(again.ids, same(glide.ids));
      final other = again.by(const Offset(1, 1));
      for (final next in [further, other]) {
        expect(next['c']!.selrect.topLeft, place + const Offset(8, 2));
        expect(next['b'], same(page['b']));
        expect(next.glideSince(second)?.way, const Offset(1, 1));
        expect(second.glideSince(next)?.way, const Offset(-1, -1));
        expect(
          {for (final shape in next.changedSince(second)) shape.id},
          {'a', 'c', 'd'},
        );
      }
      expect(further.glideSince(page)?.way, const Offset(8, 2));
      // Something else moves on top of it.
      final both = PageGlide(second, ['b']).by(const Offset(0, 5));
      expect(both['c']!.selrect.topLeft, place + const Offset(7, 1));
      expect(both['b']!.selrect.top, page['b']!.selrect.top + 5);
      expect(both.glideSince(second)?.way, const Offset(0, 5));

      // With a change, it is an ordinary page again.
      page = second.withShapes({'b': at('b', 200)});
      expect(page.glideSince(second), isNull);
      expect(page['d']!.selrect.left, second['d']!.selrect.left);
      expect(page['b']!.selrect.left, 200);
    }
  });

  test('a state stays as it was', () {
    final first = ShapeMap({'a': _shape('a'), 'b': _shape('b')});
    final a = first['a'];
    final second = first.replaced({'a': _shape('a'), 'c': _shape('c')}, {'b'});
    expect(first['a'], same(a));
    expect(first.keys, ['a', 'b']);
    expect(second.keys, ['a', 'c']);
    expect(second['b'], isNull);
    expect(first.changedSince(first), isEmpty);
    expect(() => first['a'] = a!, throwsUnsupportedError);
  });
}
