import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Checks signatures made with Ed25519, see RFC 8032. Sparkle signs updates
/// this way. There is nothing secret in it, so it does not matter how long it
/// takes.

final BigInt _prime = (BigInt.one << 255) - BigInt.from(19);

/// So many different points there are.
final BigInt _order =
    (BigInt.one << 252) +
    BigInt.parse('27742317777372353535851937790883648493');

final BigInt _d =
    -BigInt.from(121665) * BigInt.from(121666).modInverse(_prime) % _prime;
final BigInt _d2 = _d * BigInt.two % _prime;

/// The square root of -1.
final BigInt _root = BigInt.two.modPow(
  (_prime - BigInt.one) >> 2,
  _prime,
);

/// A point on the curve: x = [x] / [z], y = [y] / [z], [t] = x · y · [z].
typedef _Point = ({BigInt x, BigInt y, BigInt z, BigInt t});

final _Point _zero = (
  x: BigInt.zero,
  y: BigInt.one,
  z: BigInt.one,
  t: BigInt.zero,
);

/// Where everyone starts from.
final _Point _base = _pointFrom(
  Uint8List(32)
    ..fillRange(0, 32, 0x66)
    ..[0] = 0x58,
)!;

/// Whether [signature] belongs to [message] and has been made with the secret
/// part of [key].
bool isSignedWith(Uint8List key, Uint8List message, Uint8List signature) {
  if (key.length != 32 || signature.length != 64) return false;
  final owner = _pointFrom(key);
  final start = Uint8List.sublistView(signature, 0, 32);
  final factor = _numberFrom(Uint8List.sublistView(signature, 32));
  // Otherwise there would be several signatures for the same message.
  if (owner == null || factor >= _order) return false;
  final hash = _hash([start, key, message]);
  final challenge = _numberFrom(hash) % _order;

  // factor · base - challenge · owner has to be where the signature starts.
  final back = (
    x: -owner.x % _prime,
    y: owner.y,
    z: owner.z,
    t: -owner.t % _prime,
  );
  var point = _zero;
  for (var bit = _order.bitLength - 1; bit >= 0; bit--) {
    point = _add(point, point);
    if (_has(factor, bit)) point = _add(point, _base);
    if (_has(challenge, bit)) point = _add(point, back);
  }
  final found = _bytesOf(point);
  for (var i = 0; i < 32; i++) {
    if (found[i] != start[i]) return false;
  }
  return true;
}

bool _has(BigInt number, int bit) => (number >> bit).isOdd;

_Point _add(_Point p, _Point q) {
  final a = (p.y - p.x) * (q.y - q.x) % _prime;
  final b = (p.y + p.x) * (q.y + q.x) % _prime;
  final c = p.t * q.t * _d2 % _prime;
  final d = p.z * q.z * BigInt.two % _prime;
  final (e, f, g, h) = (b - a, d - c, d + c, b + a);
  return (
    x: e * f % _prime,
    y: g * h % _prime,
    z: f * g % _prime,
    t: e * h % _prime,
  );
}

/// The bytes only have y and whether x is odd. `null` if there is no such
/// point.
_Point? _pointFrom(Uint8List bytes) {
  final number = _numberFrom(bytes);
  final isOdd = _has(number, 255);
  final y = number.toUnsigned(255);
  if (y >= _prime) return null;
  // x² = (y² - 1) / (d · y² + 1)
  final u = (y * y - BigInt.one) % _prime;
  final v = (_d * y * y + BigInt.one) % _prime;
  final v3 = v * v * v % _prime;
  var x =
      u *
      v3 *
      (u * v3 * v3 * v % _prime).modPow(
        (_prime - BigInt.from(5)) >> 3,
        _prime,
      ) %
      _prime;
  final square = v * x * x % _prime;
  if (square != u) {
    if (square != -u % _prime) return null;
    x = x * _root % _prime;
  }
  if (x.isOdd != isOdd) {
    if (x == BigInt.zero) return null;
    x = _prime - x;
  }
  return (x: x, y: y, z: BigInt.one, t: x * y % _prime);
}

Uint8List _bytesOf(_Point point) {
  final inverse = point.z.modInverse(_prime);
  final x = point.x * inverse % _prime;
  var y = point.y * inverse % _prime;
  final bytes = Uint8List(32);
  final low = BigInt.from(0xff);
  for (var i = 0; i < 32; i++) {
    bytes[i] = (y & low).toInt();
    y >>= 8;
  }
  if (x.isOdd) bytes[31] |= 0x80;
  return bytes;
}

/// The lowest byte comes first.
BigInt _numberFrom(Uint8List bytes) {
  var number = BigInt.zero;
  for (final byte in bytes.reversed) {
    number = (number << 8) | BigInt.from(byte);
  }
  return number;
}

Uint8List _hash(List<Uint8List> parts) {
  final result = _Result();
  final hash = sha512.startChunkedConversion(result);
  parts.forEach(hash.add);
  hash.close();
  return Uint8List.fromList(result.digest!.bytes);
}

class _Result implements Sink<Digest> {
  Digest? digest;

  @override
  void add(Digest data) => digest = data;

  @override
  void close() {}
}
