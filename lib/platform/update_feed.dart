import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../format/ed25519.dart';

/// Public part of the key that signs every release, as in
/// `macos/Runner/Info.plist`. The secret part is in the keychain of the one who
/// makes them, see docs/ci.md. Without one, the app only points to new versions
/// and does not install them.
///
/// Tests on real machines bring a key and a feed of their own.
const String updateKey = String.fromEnvironment(
  'UPDATE_KEY',
  defaultValue: '4RehFGZeiSovl67nLZTMgu+wu1u6caNQpA1qiFWQUQA=',
);

const String _feed = String.fromEnvironment(
  'UPDATE_FEED',
  defaultValue:
      'https://github.com/girafic/punktir/releases/latest/download/appcast.xml',
);

final Uri updateFeed = Uri.parse(_feed);

/// The installer of a newer version, from the list that comes with every
/// release. Sparkle on the Mac reads the same list on its own.
///
/// The list is signed itself. So nobody can offer an old version as a new one,
/// even with everything but the key in their hands.
class UpdateFile {
  const UpdateFile({
    required this.version,
    required this.url,
    required this.size,
    required this.signature,
  });

  final String version;

  /// Can count from the place of the list.
  final Uri url;
  final int size;
  final Uint8List signature;

  /// The one for [system] in [feed], `null` if there is none. Throws a
  /// [FormatException] if the list does not come from the owner of [key].
  static UpdateFile? read(
    Uint8List feed, {
    required Uint8List key,
    required String system,
  }) {
    final document = XmlDocument.parse(utf8.decode(_contentOf(feed, key)));
    for (final item in document.descendantElements) {
      if (item.name.local != 'item') continue;
      for (final file in item.childElements) {
        if (file.name.local != 'enclosure') continue;
        final values = {
          for (final attribute in file.attributes)
            attribute.name.qualified: attribute.value,
        };
        if (values['sparkle:os'] != system) continue;
        final version = [
          for (final element in item.childElements)
            if (element.name.qualified == 'sparkle:shortVersionString')
              element.innerText.trim(),
        ].firstOrNull;
        if (version == null || !_version.hasMatch(version)) {
          throw const FormatException('No version');
        }
        return UpdateFile(
          version: version,
          url: Uri.parse(values['url'] ?? ''),
          size: int.parse(values['length'] ?? ''),
          signature: base64Decode(values['sparkle:edSignature'] ?? ''),
        );
      }
    }
    return null;
  }

  /// It becomes part of a file name.
  static final RegExp _version = RegExp(r'^\d+(\.\d+)*$');

  static const String _start = '<!-- sparkle-signatures:\n';

  /// Everything before the comment at the end that `sign_update` has put there.
  static Uint8List _contentOf(Uint8List feed, Uint8List key) {
    // One character per byte, for the positions.
    final text = latin1.decode(feed);
    final start = text.lastIndexOf(_start);
    final end = start < 0 ? -1 : text.indexOf('-->', start);
    if (end < 0) throw const FormatException('No signature');
    String? signature;
    for (final line in text.substring(start, end).split('\n')) {
      const label = 'edSignature:';
      if (line.startsWith(label)) signature = line.substring(label.length);
    }
    final content = Uint8List.sublistView(feed, 0, start);
    if (signature == null ||
        !isSignedWith(key, content, base64Decode(signature.trim()))) {
      throw const FormatException('Wrong signature');
    }
    return content;
  }
}
