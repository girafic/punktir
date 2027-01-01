import 'dart:io';

import 'package:flutter/foundation.dart';

/// Where the packages from `linux/packaging/build.sh` tell apt, dnf and zypper
/// about new versions.
const List<String> _sources = [
  '/etc/apt/sources.list.d/punktir.sources',
  '/etc/yum.repos.d/punktir.repo',
  '/etc/zypp/repos.d/punktir.repo',
];

final RegExp _off = RegExp(
  r'^\s*enabled\s*[:=]\s*(no|false|0)\s*$',
  multiLine: true,
  caseSensitive: false,
);

/// Whether the system installs new versions together with its other updates.
/// That is so for the packages, if nobody has turned it off, and not for the
/// archive.
bool isUpdatedBySystem({
  String? program,
  List<String> sources = _sources,
}) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) return false;
  if ((program ?? Platform.resolvedExecutable) != '/usr/lib/punktir/punktir') {
    return false;
  }
  for (final source in sources) {
    try {
      if (!_off.hasMatch(File(source).readAsStringSync())) return true;
    } on FileSystemException {
      // Another package manager.
    }
  }
  return false;
}
