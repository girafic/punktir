import 'dart:ui';

import '../editor/prototype_editor.dart';
import '../format/json_utils.dart';
import '../model/document.dart';
import '../model/interaction.dart';
import '../model/shape.dart';
import 'protocol.dart';

/// Interactions in the notation of the tools.

const Set<String> _sides = {'right', 'left', 'down', 'up'};

const Json interactionSchema = {
  'type': 'array',
  'description':
      'Prototype. Only for boards and shapes inside a board, replaces the whole list, [] removes '
      'all. The first link of a board also creates a flow.',
  'items': {
    'type': 'object',
    'properties': {
      'on': {
        'type': 'string',
        'enum': ['click', 'mouse-enter', 'mouse-leave', 'after-delay'],
        'description': 'Default click. after-delay is for boards only.',
      },
      'delay': {'type': 'number', 'description': 'Milliseconds'},
      'action': {
        'type': 'string',
        'enum': [
          'navigate',
          'open-overlay',
          'toggle-overlay',
          'close-overlay',
          'prev-screen',
          'open-url',
        ],
        'description': 'Default navigate',
      },
      'to': {
        'type': 'string',
        'description': 'Id of the target board on the same page',
      },
      'url': {'type': 'string'},
      'preserveScroll': {'type': 'boolean'},
      'position': {
        'type': ['string', 'object'],
        'description':
            'Overlays: center (default), top-left, top-center, top-right, bottom-left, '
            'bottom-center, bottom-right or {x, y} for a fixed place in the board',
      },
      'relativeTo': {
        'type': 'string',
        'description':
            'Overlays: id of the shape or board that position refers to, default is the board',
      },
      'closeOnClickOutside': {'type': 'boolean'},
      'dimBackground': {'type': 'boolean'},
      'animation': {
        'type': 'object',
        'properties': {
          'type': {
            'type': 'string',
            'enum': ['dissolve', 'slide', 'push'],
            'description': 'push only for navigate',
          },
          'duration': {'type': 'number', 'description': 'Milliseconds'},
          'easing': {
            'type': 'string',
            'enum': ['linear', 'ease', 'ease-in', 'ease-out', 'ease-in-out'],
          },
          'direction': {
            'type': 'string',
            'enum': ['right', 'left', 'down', 'up'],
          },
          'out': {
            'type': 'boolean',
            'description': 'slide: move the old board out instead',
          },
          'offset': {
            'type': 'boolean',
            'description': 'slide: shift and fade the other board a little',
          },
        },
        'additionalProperties': false,
      },
    },
    'additionalProperties': false,
  },
};

Json describeLink(Interaction link) => {
  'on': link.event,
  if (link.hasDelay) 'delay': link.delay,
  'action': link.action,
  'to': ?link.target,
  if (link.hasUrl) 'url': link.url,
  if (link.hasPreserveScroll && link.preserveScroll) 'preserveScroll': true,
  if (link.isOverlay) ...{
    'position': link.isManual
        ? {'x': link.overlayPosition.dx, 'y': link.overlayPosition.dy}
        : link.overlayPosType,
    'relativeTo': ?link.relativeTo,
    if (link.closesOutside) 'closeOnClickOutside': true,
    if (link.dimsBackground) 'dimBackground': true,
  },
  if (link.animation case final animation?)
    'animation': {
      'type': animation.type,
      'duration': animation.duration.inMilliseconds,
      'easing': animation.easing,
      if (animation.type != 'dissolve') 'direction': animation.direction,
      if (animation.isOut) 'out': true,
      if (animation.hasOffsetEffect) 'offset': true,
    },
};

T _oneOf<T>(String key, Object? value, Iterable<T> allowed, T fallback) {
  if (value == null) return fallback;
  if (allowed.contains(value)) return value as T;
  throw ToolError('$key must be one of ${allowed.join(', ')}, not $value.');
}

/// Whole list for [shape] from the values of the tool.
List<Interaction> parseLinks(Object? source, Shape shape, PenpotPage page) {
  if (source is! List) throw const ToolError('interactions must be a list.');
  if (source.isNotEmpty && !PrototypeEditor.canLink(shape)) {
    throw ToolError('"${shape.name}" lies in no board and cannot be linked.');
  }
  return [for (final entry in source) _parse(entry, shape, page)];
}

Interaction _parse(Object? source, Shape shape, PenpotPage page) {
  final json = asJson(source);
  if (json == null) throw ToolError('Not an interaction: $source');
  final event = _oneOf('on', json['on'], Interaction.events.keys, 'click');
  if (event == 'after-delay' && shape.type != ShapeType.frame) {
    throw const ToolError('after-delay only works on boards.');
  }
  final action = _oneOf(
    'action',
    json['action'],
    Interaction.actions.keys,
    json['url'] == null ? 'navigate' : 'open-url',
  );
  final to = json['to'];
  if (to != null && page['$to']?.type != ShapeType.frame) {
    throw ToolError('There is no board $to on this page.');
  }
  if (to == null && action != 'close-overlay') {
    if (Interaction({'actionType': action}).hasDestination) {
      throw ToolError('$action needs a board in "to".');
    }
  }
  var link = Interaction.initial(
    shape.id,
    destination: to as String?,
  ).withEvent(event).withAction(action);
  if (asDouble(json['delay']) case final delay?) link = link.withDelay(delay);
  if (link.hasUrl) {
    final url = Interaction.normalizeUrl('${json['url'] ?? ''}');
    if (url == null) throw ToolError('Not a web address: ${json['url']}');
    link = link.withUrl(url);
  }
  if (json['preserveScroll'] case final bool keep) {
    link = link.withPreserveScroll(keep);
  }
  if (link.isOverlay) {
    final relative = json['relativeTo'];
    if (relative != null && page['$relative'] == null) {
      throw ToolError('No shape with id $relative on this page.');
    }
    final at = asJson(json['position']);
    link = at != null
        ? link
              .withOverlayPosType('manual', shape, page)
              .withOverlayPosition(
                Offset(doubleOr(at['x'], 0), doubleOr(at['y'], 0)),
              )
        : link
              .withOverlayPosType(
                _oneOf(
                  'position',
                  json['position'],
                  Interaction.positions.keys,
                  'center',
                ),
                shape,
                page,
              )
              .withRelativeTo(relative as String?);
    link = link
        .withClosesOutside(json['closeOnClickOutside'] == true)
        .withDimsBackground(json['dimBackground'] == true);
  }
  final animation = asJson(json['animation']);
  if (animation == null || !link.canAnimate) return link;
  final type = _oneOf<String?>(
    'animation.type',
    animation['type'],
    Interaction.animations.keys,
    null,
  );
  if (type == null) throw const ToolError('animation needs a type.');
  if (type == 'push' && action != 'navigate') {
    throw const ToolError('push only works with navigate.');
  }
  return link.withAnimationType(type).withAnimation({
    'duration': doubleOr(animation['duration'], 300).round(),
    'easing': _oneOf(
      'animation.easing',
      animation['easing'],
      Interaction.easings.keys,
      'linear',
    ),
    if (type != 'dissolve')
      'direction': _oneOf(
        'animation.direction',
        animation['direction'],
        _sides,
        'right',
      ),
    if (type == 'slide') ...{
      'way': animation['out'] == true ? 'out' : 'in',
      'offsetEffect': animation['offset'] == true,
    },
  });
}
