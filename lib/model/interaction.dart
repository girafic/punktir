import 'dart:math' as math;
import 'dart:ui';

import '../format/json_utils.dart';
import '../l10n/l10n.dart';
import 'document.dart';
import 'shape.dart';

/// Links in the prototype, after `types/shape/interactions.cljc` from Penpot.
///
/// If the action changes, the values of the old one stay. They are still there
/// if someone switches back. The `has…` queries tell what currently counts.
extension type const Interaction(Json json) {
  /// Default for a new link on [shapeId].
  Interaction.initial(String shapeId, {String? destination})
    : this({
        'eventType': 'click',
        'actionType': 'navigate',
        'preserveScroll': false,
        'positionRelativeTo': shapeId,
        'destination': ?destination,
      });

  /// Triggers with their label. Penpot no longer offers the last two, but plays
  /// them.
  static Map<String, String> get events => {
    'click': tr('On Click'),
    'mouse-enter': tr('Mouse enter'),
    'mouse-leave': tr('Mouse leave'),
    'after-delay': tr('After delay'),
    'mouse-over': tr('While hovering'),
    'mouse-press': tr('While Pressing'),
  };

  static Map<String, String> get actions => {
    'navigate': tr('Navigate to'),
    'open-overlay': tr('Open overlay'),
    'toggle-overlay': tr('Toggle overlay'),
    'close-overlay': tr('Close overlay'),
    'prev-screen': tr('Previous screen'),
    'open-url': tr('Open URL'),
  };

  static Map<String, String> get positions => {
    'manual': tr('Manual'),
    'center': tr('Center'),
    'top-left': tr('Top left'),
    'top-right': tr('Top right'),
    'top-center': tr('Top center'),
    'bottom-left': tr('Bottom left'),
    'bottom-right': tr('Bottom right'),
    'bottom-center': tr('Bottom center'),
  };

  static Map<String, String> get animations => {
    'dissolve': tr('Dissolve'),
    'slide': tr('Slide'),
    'push': tr('Push'),
  };

  static Map<String, String> get easings => {
    'linear': tr('Linear'),
    'ease': tr('Ease'),
    'ease-in': tr('Ease in'),
    'ease-out': tr('Ease out'),
    'ease-in-out': tr('Ease in out'),
  };

  /// Links of [shape] in their order.
  static List<Interaction> of(Shape shape) => [
    for (final json in asJsonList(shape.json['interactions']))
      Interaction(json),
  ];

  String get event => json['eventType'] as String? ?? 'click';
  String get action => json['actionType'] as String? ?? 'navigate';
  String? get destination => json['destination'] as String?;

  bool get hasDelay => event == 'after-delay';
  int get delay => doubleOr(json['delay'], 600).round();

  bool get hasDestination => const {
    'navigate',
    'open-overlay',
    'toggle-overlay',
    'close-overlay',
  }.contains(action);

  /// Target that the action really uses.
  String? get target => hasDestination ? destination : null;

  bool get hasPreserveScroll => action == 'navigate';
  bool get preserveScroll => json['preserveScroll'] == true;

  bool get hasUrl => action == 'open-url';
  String get url => json['url'] as String? ?? '';

  bool get isOverlay => action == 'open-overlay' || action == 'toggle-overlay';
  String get overlayPosType => json['overlayPosType'] as String? ?? 'center';
  bool get isManual => overlayPosType == 'manual';
  Offset get overlayPosition {
    final at = asJson(json['overlayPosition']);
    return Offset(doubleOr(at?['x'], 0), doubleOr(at?['y'], 0));
  }

  /// Shape an overlay is aligned to, `null` for the board.
  String? get relativeTo => json['positionRelativeTo'] as String?;
  bool get closesOutside => json['closeClickOutside'] == true;
  bool get dimsBackground => json['backgroundOverlay'] == true;

  bool get canAnimate => hasDestination;
  BoardAnimation? get animation => canAnimate
      ? BoardAnimation.parse(json['animation'], overlay: action != 'navigate')
      : null;

  Interaction _with(Json patch) {
    final next = {...json, ...patch};
    patch.forEach((key, value) {
      if (value == null) next.remove(key);
    });
    return Interaction(next);
  }

  Interaction withEvent(String event) => _with({
    'eventType': event,
    if (event == 'after-delay') 'delay': json['delay'] ?? 600,
  });

  Interaction withDelay(double delay) => _with({'delay': delay.round()});

  Interaction withAction(String action) => _with({
    'actionType': action,
    if (action == 'navigate') 'preserveScroll': preserveScroll,
    if (action == 'open-overlay' || action == 'toggle-overlay') ...{
      'overlayPosType': overlayPosType,
      'overlayPosition': json['overlayPosition'] ?? const {'x': 0, 'y': 0},
    },
    if (action == 'open-url') 'url': url,
    // Overlays cannot slide.
    if (action != 'navigate' &&
        asJson(json['animation'])?['animationType'] == 'push')
      'animation': null,
  });

  Interaction withDestination(String? id) => _with({
    'destination': id,
    if (isOverlay) ...{
      'overlayPosType': 'center',
      'overlayPosition': const {'x': 0, 'y': 0},
    },
  });

  /// Sets the position of the overlay. Set by hand, it starts in the middle of
  /// the board that [shape] belongs to.
  Interaction withOverlayPosType(String type, Shape shape, PenpotPage page) {
    var at = Offset.zero;
    final board = page[destination ?? ''];
    if (type == 'manual' && board != null) {
      final from = shape.type == ShapeType.frame
          ? shape
          : page[shape.json['frameId'] as String? ?? kRootId];
      if (from != null) {
        final space = from.selrect.size;
        at = Offset(
          (space.width - board.selrect.width) / 2,
          (space.height - board.selrect.height) / 2,
        );
      }
    }
    return _with({
      'overlayPosType': type,
      'overlayPosition': Shape.pointToJson(at),
      if (type == 'manual') 'positionRelativeTo': shape.id,
    });
  }

  Interaction withOverlayPosition(Offset at) => _with({
    'overlayPosType': 'manual',
    'overlayPosition': Shape.pointToJson(at),
  });

  Interaction withRelativeTo(String? id) => _with({'positionRelativeTo': id});
  Interaction withClosesOutside(bool value) =>
      _with({'closeClickOutside': value});
  Interaction withDimsBackground(bool value) =>
      _with({'backgroundOverlay': value});
  Interaction withPreserveScroll(bool value) =>
      _with({'preserveScroll': value});
  Interaction withUrl(String url) => _with({'url': url});

  Interaction withAnimationType(String? type) {
    if (type == null) return _with({'animation': null});
    final old = asJson(json['animation']) ?? const {};
    return _with({
      'animation': {
        ...old,
        'animationType': type,
        'duration': old['duration'] ?? 300,
        'easing': old['easing'] ?? 'linear',
        if (type == 'slide') ...{
          'way': old['way'] ?? 'in',
          'offsetEffect': old['offsetEffect'] ?? false,
        },
        if (type != 'dissolve') 'direction': old['direction'] ?? 'right',
      },
    });
  }

  Interaction withAnimation(Json patch) => _with({
    'animation': {...?asJson(json['animation']), ...patch},
  });

  /// Address in a form that Penpot accepts, otherwise `null`. Without a
  /// protocol, `http://` is put in front, others than http and https are not
  /// valid.
  static String? normalizeUrl(String text) {
    final value = text.trim();
    // A number after the colon is a port, `localhost:3000`.
    final hasScheme = RegExp(
      r'^[a-z][a-z0-9+.-]*:(?!\d)',
      caseSensitive: false,
    ).hasMatch(value);
    final whole = hasScheme ? value : 'http://$value';
    if (whole.contains(RegExp(r'\s'))) return null;
    final uri = Uri.tryParse(whole);
    return uri != null &&
            (uri.isScheme('http') || uri.isScheme('https')) &&
            uri.host.isNotEmpty
        ? whole
        : null;
  }
}

/// Movement when changing a board or opening an overlay.
class BoardAnimation {
  const BoardAnimation({
    required this.type,
    required this.duration,
    required this.easing,
    required this.direction,
    required this.isOut,
    required this.hasOffsetEffect,
  });

  /// [overlay] leaves out what does not apply there.
  static BoardAnimation? parse(Object? source, {required bool overlay}) {
    final json = asJson(source);
    final type = json?['animationType'];
    if (json == null ||
        !Interaction.animations.containsKey(type) ||
        overlay && type == 'push') {
      return null;
    }
    final slides = type == 'slide' && !overlay;
    return BoardAnimation(
      type: type as String,
      duration: Duration(
        milliseconds: math.max(0, doubleOr(json['duration'], 300).round()),
      ),
      easing: json['easing'] as String? ?? 'linear',
      direction: json['direction'] as String? ?? 'right',
      isOut: slides && json['way'] == 'out',
      hasOffsetEffect: slides && json['offsetEffect'] == true,
    );
  }

  final String type;
  final Duration duration;
  final String easing;
  final String direction;

  /// The old board moves out instead of the new one moving in.
  final bool isOut;
  final bool hasOffsetEffect;

  /// Direction as a vector in screen coordinates.
  Offset get vector => switch (direction) {
    'left' => const Offset(-1, 0),
    'up' => const Offset(0, -1),
    'down' => const Offset(0, 1),
    _ => const Offset(1, 0),
  };

  /// The same movement in the opposite direction.
  BoardAnimation get reversed => BoardAnimation(
    type: type,
    duration: duration,
    easing: easing,
    direction: switch (direction) {
      'left' => 'right',
      'up' => 'down',
      'down' => 'up',
      _ => 'left',
    },
    isOut: isOut,
    hasOffsetEffect: hasOffsetEffect,
  );
}

/// Entry point into a prototype.
typedef PrototypeFlow = ({String id, String name, String board});

/// Flows of the page, sorted by name, numbers in them by their value.
List<PrototypeFlow> flowsOf(PenpotPage page) {
  final flows = <PrototypeFlow>[
    for (final entry
        in (asJson(page.meta['flows']) ?? const {}).values.map(asJson).nonNulls)
      if ((entry['id'], entry['startingFrame']) case (
        final String id,
        final String board,
      ))
        (id: id, name: entry['name'] as String? ?? '', board: board),
  ];
  return flows..sort((a, b) {
    final result = _compareNames(a.name, b.name);
    return result != 0 ? result : a.id.compareTo(b.id);
  });
}

int _compareNames(String a, String b) {
  final parts = RegExp(r'\d+|\D+');
  final left = [for (final m in parts.allMatches(a)) m[0]!];
  final right = [for (final m in parts.allMatches(b)) m[0]!];
  for (var i = 0; i < math.min(left.length, right.length); i++) {
    final x = BigInt.tryParse(left[i]);
    final y = BigInt.tryParse(right[i]);
    final result = x != null && y != null
        ? x.compareTo(y)
        : left[i].compareTo(right[i]);
    if (result != 0) return result;
  }
  return left.length.compareTo(right.length);
}

/// All boards of the page from back to front, nested ones after the board
/// around them. Without [hidden] only those that the view mode shows.
List<Shape> boardsOf(PenpotPage page, {bool hidden = false}) {
  final result = <Shape>[];
  void visit(Iterable<String> ids) {
    for (final id in ids) {
      final shape = page[id];
      if (shape == null) continue;
      if (shape.type == ShapeType.frame &&
          (hidden || shape.json['hideInViewer'] != true)) {
        result.add(shape);
      }
      visit(page.paintOrderOf(shape));
    }
  }

  visit(page.root.children);
  return result;
}

/// Position of an overlay relative to the board it starts from,
/// `calc-overlay-position` from Penpot.
///
/// [offset] is the position of the board that [shape] is in, in case it is an
/// overlay itself. [open] are the open overlays.
Offset overlayPlace(
  PenpotPage page,
  Interaction link,
  Shape shape, {
  required Shape base,
  required Offset offset,
  required Set<String> open,
}) {
  final overlay = page[link.destination ?? ''];
  if (overlay == null) return Offset.zero;
  // Except when set by hand, a board that the overlay starts from counts as
  // content.
  bool isBoard(Shape s) =>
      s.type == ShapeType.frame && (link.isManual || s.id != shape.id);
  Shape? boardOf(Shape s) =>
      isBoard(s) ? s : page[s.json['frameId'] as String? ?? kRootId];

  final anchorId = link.isManual
      ? isBoard(shape)
            ? shape.json['frameId'] as String?
            : shape.id
      : link.relativeTo;
  final anchor = page[anchorId ?? ''] ?? base;
  Shape baseOf(Shape s) {
    if (isBoard(s)) return s;
    final parent = page[s.parentId];
    return open.isEmpty || parent == null ? base : baseOf(parent);
  }

  final around = baseOf(anchor);
  var from = offset;
  final own = boardOf(shape);
  if (link.isManual &&
      own != null &&
      !own.isRoot &&
      own.json['frameId'] != kRootId) {
    from += own.selrect.topLeft;
  }
  final box = anchor.selrect;
  final size = overlay.selrect.size;
  final shift = box.topLeft - around.selrect.topLeft;
  final corner = link.relativeTo == null && !link.isManual
      ? Offset.zero
      : from + shift;
  final right = box.width - size.width;
  final below = box.height - size.height;
  return corner +
      switch (link.overlayPosType) {
        'top-left' => Offset.zero,
        'top-right' => Offset(right, 0),
        'top-center' => Offset(right / 2, 0),
        'bottom-left' => Offset(0, below),
        'bottom-right' => Offset(right, below),
        'bottom-center' => Offset(right / 2, below),
        'manual' =>
          isBoard(anchor) ? link.overlayPosition : link.overlayPosition - shift,
        _ => Offset(right / 2, below / 2),
      };
}
