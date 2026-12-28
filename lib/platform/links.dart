import 'package:url_launcher/url_launcher.dart';

/// Opens a web address in the browser. Nothing other than http and https, the
/// addresses are in files that can come from anywhere.
Future<bool> openLink(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
    return false;
  }
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}
