import 'dart:convert';
import 'dart:typed_data';

import '../../format/json_utils.dart';

/// An object of the app in the hands of a plugin, for example a layer. It only
/// contains where to find it, reading happens anew with every access.
class PluginRef {
  const PluginRef(this.kind, this.data);

  /// Layer [id] on the page [page] of the file [file]. [type] determines which
  /// properties it has.
  PluginRef.shape({
    required String file,
    required String page,
    required String id,
    required String type,
  }) : this('shape', {'i': id, 'p': page, 'f': file, 't': type});

  final String kind;
  final Json data;

  String get id => '${data['i']}';
  String get page => '${data['p']}';
  String get file => '${data['f']}';
  bool get isShape => kind == 'shape';

  /// An object at the same place that belongs to this one.
  PluginRef part(String kind, [Json more = const {}]) =>
      PluginRef(kind, {...data, ...more}..remove('t'));

  Json toJson() => {'k': kind, ...data};

  @override
  String toString() => '[$kind $id]';
}

/// A value that Penpot rejects. The plugin gets a message on the console or, if
/// it wants that, an error.
class NotValid implements Exception {
  const NotValid(this.code, [this.value]);

  final String code;
  final Object? value;
}

/// An error that always arrives in the plugin.
class PluginError implements Exception {
  const PluginError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// `undefined`, as opposed to `null`.
const Object undefined = _Undefined();

class _Undefined {
  const _Undefined();

  @override
  String toString() => 'undefined';
}

/// Something that only makes sense in the plugin, for example a function.
class Opaque {
  const Opaque(this.name);

  final String name;

  @override
  String toString() => '#$name';
}

/// Turns the JSON of the plugin back into values.
Object? fromWire(Object? value) {
  if (value is List) return [for (final item in value) fromWire(item)];
  if (value is! Map) return value;
  if (value[r'$'] case final Map<dynamic, dynamic> ref) {
    final data = ref.cast<String, dynamic>();
    return PluginRef('${data['k']}', {...data}..remove('k'));
  }
  if (value.containsKey(r'$u')) return null;
  if (value[r'$n'] case final String text) {
    return text == 'NaN'
        ? double.nan
        : text.startsWith('-')
        ? double.negativeInfinity
        : double.infinity;
  }
  if (value[r'$i'] case final String text) return BigInt.parse(text);
  if (value[r'$b'] case final String text) return base64Decode(text);
  if (value[r'$d'] case final num time) {
    return DateTime.fromMillisecondsSinceEpoch(time.toInt());
  }
  if (value.containsKey(r'$f')) return const Opaque('function');
  if (value.containsKey(r'$s')) return const Opaque('symbol');
  return <String, dynamic>{
    for (final MapEntry(:key, :value) in value.entries)
      // For Penpot there is no difference between what is missing and what is
      // empty.
      if (fromWire(value) case final item?) '$key': item,
  };
}

/// Turns a value into JSON for the plugin. [promise] gives a `Future` a number
/// under which its answer comes later.
Object? toWire(Object? value, int Function(Future<Object?> future) promise) =>
    switch (value) {
      null || String() || bool() => value,
      final int number => number,
      final double number when number.isFinite => number,
      final double number => {r'$n': '$number'},
      _Undefined() => const {r'$u': 1},
      PluginRef() => {r'$': value.toJson()},
      Uint8List() => {r'$b': base64Encode(value)},
      DateTime() => {r'$d': value.millisecondsSinceEpoch},
      Future<Object?>() => {r'$p': promise(value)},
      Iterable<Object?>() => [for (final item in value) toWire(item, promise)],
      Map<Object?, Object?>() => {
        for (final MapEntry(:key, :value) in value.entries)
          if (value != null) '$key': toWire(value, promise),
      },
      _ => throw ArgumentError.value(value, 'value', 'cannot be transferred'),
    };

/// Short form of a value for messages.
String describeValue(Object? value, [int depth = 0]) {
  if (value is double && value == value.roundToDouble() && value.abs() < 1e15) {
    return '${value.toInt()}';
  }
  if (value is String && depth == 0 || value is num || value is bool) {
    return '$value';
  }
  if (value == null) return 'null';
  if (value is String) return jsonEncode(value);
  if (value is Uint8List) return '#bytes';
  if (depth >= 2) return '…';
  if (value is List) {
    return '[${value.take(5).map((v) => describeValue(v, depth + 1)).join(' ')}'
        '${value.length > 5 ? ' …' : ''}]';
  }
  if (value is Map) {
    return '{${value.entries.take(5).map((e) => '${e.key} ${describeValue(e.value, depth + 1)}').join(', ')}'
        '${value.length > 5 ? ', …' : ''}}';
  }
  return '$value';
}
