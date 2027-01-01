#!/usr/bin/env python3
"""Writes appcast.xml, the list from which installed apps update themselves:

  python3 tool/updates/feed.py --version 0.55.0 --build 63 \\
    --macos punktir-0.55.0-macos.dmg \\
    --windows punktir-0.55.0-windows-x64-setup.exe \\
    --android punktir-0.55.0-android.apk appcast.xml

tool/release.sh does that for a release. The files get a signature with the key
from tool/updates/key.sh, and so does the list. Whoever changes one of them
afterwards makes it worthless. Tests bring a key of their own with --key.
"""

import argparse
import os
from xml.sax.saxutils import quoteattr

from signing import Key

RELEASES = "https://github.com/girafic/punktir/releases"


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True, help="CFBundleVersion")
    parser.add_argument("--macos")
    parser.add_argument("--windows")
    parser.add_argument("--android")
    parser.add_argument("--base", help="where the files will be")
    parser.add_argument("--key", help="file with a secret key, for tests")
    parser.add_argument("target")
    args = parser.parse_args()
    key = Key(args.key)
    base = args.base or f"{RELEASES}/download/v{args.version}"

    items = []
    # Sparkle takes every file without a system for one of its own.
    for system in ("macos", "windows", "android"):
        path = getattr(args, system)
        if not path:
            continue
        name = os.path.basename(path)
        items.append(f"""
    <item>
      <title>Punktir {args.version}</title>
      <link>{RELEASES}/tag/v{args.version}</link>
      <sparkle:version>{args.build}</sparkle:version>
      <sparkle:shortVersionString>{args.version}</sparkle:shortVersionString>{
        '''
      <sparkle:minimumSystemVersion>12.0</sparkle:minimumSystemVersion>'''
        if system == "macos" else ""}
      <enclosure sparkle:os="{system}" url={quoteattr(f"{base}/{name}")} length="{os.path.getsize(path)}" type="application/octet-stream" sparkle:edSignature="{key.sign_file(path)}"/>
    </item>""")

    with open(args.target, "w", encoding="utf-8", newline="\n") as file:
        file.write(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Punktir</title>
    <sparkle:bundleIdentifier>de.girafic.punktir</sparkle:bundleIdentifier>{"".join(items)}
  </channel>
</rss>
""")
    key.sign_list(args.target)


if __name__ == "__main__":
    main()
