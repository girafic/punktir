import 'dart:convert';

import '../model/document.dart';

/// Address of an image from the file. With [embed] the content is in it as
/// `data:`, otherwise there is only a readable placeholder. `null` if the image
/// is missing.
String? mediaUrl(PenpotDocument document, String id, {required bool embed}) {
  final path = document.mediaToObject[id];
  final bytes = document.entries[path];
  if (path == null || bytes == null) return null;
  final ending = path.split('.').last.toLowerCase();
  if (!embed) return 'images/${id.substring(id.length - 12)}.$ending';
  final type = switch (ending) {
    'jpg' => 'jpeg',
    'svg' => 'svg+xml',
    _ => ending,
  };
  return 'data:image/$type;base64,${base64Encode(bytes)}';
}
