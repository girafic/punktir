// Adds what `flutter create` cannot know. Run once after flutter create
// --platforms=macos,windows,linux,ios,android --project-name punktir . as:
// dart run tool/setup.dart
import 'dart:io';

void main() {
  // Sandbox permission for the dialogs for opening and saving.
  for (final name in ['DebugProfile', 'Release']) {
    _insert(
      'macos/Runner/$name.entitlements',
      'com.apple.security.files.user-selected.read-write',
      '\t<key>com.apple.security.files.user-selected.read-write</key>\n\t<true/>\n',
    );
    // For “Recent”.
    _insert(
      'macos/Runner/$name.entitlements',
      'com.apple.security.files.bookmarks.app-scope',
      '\t<key>com.apple.security.files.bookmarks.app-scope</key>\n\t<true/>\n',
    );
    // For the Penpot server.
    _insert(
      'macos/Runner/$name.entitlements',
      'com.apple.security.network.client',
      '\t<key>com.apple.security.network.client</key>\n\t<true/>\n',
    );
    // For the AI connection, it only listens on 127.0.0.1.
    _insert(
      'macos/Runner/$name.entitlements',
      'com.apple.security.network.server',
      '\t<key>com.apple.security.network.server</key>\n\t<true/>\n',
    );
  }
  // Make saved files visible in the app “Files”.
  _insert(
    'ios/Runner/Info.plist',
    'UIFileSharingEnabled',
    '\t<key>UIFileSharingEnabled</key>\n\t<true/>\n'
        '\t<key>LSSupportsOpeningDocumentsInPlace</key>\n\t<true/>\n',
  );
  // iOS asks this if the Penpot server is in the home network.
  _insert(
    'ios/Runner/Info.plist',
    'NSLocalNetworkUsageDescription',
    '\t<key>NSLocalNetworkUsageDescription</key>\n'
        '\t<string>Connects to your Penpot server in the local network.</string>\n',
  );
  // Missing in the template for release versions.
  _insert(
    'android/app/src/main/AndroidManifest.xml',
    'android.permission.INTERNET',
    '    <uses-permission android:name="android.permission.INTERNET"/>\n',
    before: '    <application',
  );
}

/// Puts [snippet] before the last occurrence of [before].
void _insert(
  String path,
  String marker,
  String snippet, {
  String before = '</dict>',
}) {
  final file = File(path);
  if (!file.existsSync()) {
    stdout.writeln('skipped, missing: $path');
    return;
  }
  final text = file.readAsStringSync();
  if (text.contains(marker)) {
    stdout.writeln('already there: $path');
    return;
  }
  final at = text.lastIndexOf(before);
  file.writeAsStringSync(text.substring(0, at) + snippet + text.substring(at));
  stdout.writeln('added: $path');
}
