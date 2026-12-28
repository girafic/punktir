import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// Penpot does not accept larger images either.
const int _mostBytes = 30 << 20;

/// Loads an image that an SVG only links to, `null` if there is none.
///
/// The SVG can come from anyone. Like Penpot's server, this therefore asks no
/// addresses in the local network, not even by a detour.
Future<Uint8List?> loadLinkedImage(Uri address) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    return await _load(client, address).timeout(const Duration(seconds: 30));
  } on Exception catch (error) {
    debugPrint('Image $address: $error');
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<Uint8List?> _load(HttpClient client, Uri address) async {
  var uri = address;
  for (var detours = 0; detours <= 3; detours++) {
    if (!uri.isScheme('http') && !uri.isScheme('https')) return null;
    final hosts = await InternetAddress.lookup(uri.host);
    if (hosts.isEmpty || !hosts.every(isPublicAddress)) return null;
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    if (response.isRedirect) {
      final next = response.headers.value(HttpHeaders.locationHeader);
      if (next == null) return null;
      uri = uri.resolve(next);
      continue;
    }
    if (response.statusCode != HttpStatus.ok) return null;
    final bytes = BytesBuilder(copy: false);
    await for (final part in response) {
      bytes.add(part);
      if (bytes.length > _mostBytes) return null;
    }
    return bytes.takeBytes();
  }
  return null;
}

/// Whether [address] is somewhere on the internet and not on this device or in
/// the local network.
@visibleForTesting
bool isPublicAddress(InternetAddress address) {
  final raw = address.rawAddress;
  if (raw.length == 4) return _isPublic(raw);
  bool starts(List<int> prefix) =>
      listEquals(raw.sublist(0, prefix.length), prefix);
  // IPv4 inside IPv6, written in different ways.
  const zeros = [0, 0, 0, 0, 0, 0, 0, 0];
  if (starts(const [...zeros, 0, 0, 0xFF, 0xFF]) ||
      starts(const [0, 0x64, 0xFF, 0x9B, ...zeros])) {
    return _isPublic(raw.sublist(12));
  }
  if (starts(const [0x20, 0x02])) return _isPublic(raw.sublist(2, 6));
  // Only 2000::/3 is on the internet, Teredo hides an address in it.
  return raw[0] & 0xE0 == 0x20 && !starts(const [0x20, 0x01, 0, 0]);
}

bool _isPublic(List<int> address) => switch (address) {
  [0 || 10 || 127, ...] => false,
  [100, >= 64 && < 128, ...] => false,
  [169, 254, ...] => false,
  [172, >= 16 && < 32, ...] => false,
  [192, 168, ...] => false,
  [>= 224, ...] => false,
  _ => true,
};
