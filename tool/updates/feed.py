#!/usr/bin/env python3
"""Writes appcast.xml, the list from which installed apps update themselves:

  python3 tool/updates/feed.py --version 0.55.0 --build 63 \\
    --macos punktir-0.55.0-macos.dmg \\
    --windows punktir-0.55.0-windows-x64-setup.exe appcast.xml

tool/dmg/build.sh does that for a release. The files get a signature with the
key from tool/updates/key.sh, and so does the list. Whoever changes one of them
afterwards makes it worthless. Tests bring a key of their own with --key. Without
a Mac, that needs the Python package cryptography.
"""

import argparse
import base64
import os
import subprocess
import sys
from xml.sax.saxutils import quoteattr

HERE = os.path.dirname(os.path.abspath(__file__))
RELEASES = "https://github.com/girafic/punktir/releases"


def with_sparkle(path, key, *options):
    script = os.path.join(HERE, "sparkle.sh")
    source = ["--ed-key-file", key] if key else ["--account", "punktir"]
    command = ["bash", script, "sign_update", *source]
    return subprocess.run(
        [*command, *options, path], check=True, stdout=subprocess.PIPE, text=True
    ).stdout.strip()


def with_key(path, key):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

    with open(key) as file:
        secret = base64.b64decode(file.read())
    with open(path, "rb") as file:
        data = file.read()
    signature = Ed25519PrivateKey.from_private_bytes(secret).sign(data)
    return base64.b64encode(signature).decode(), len(data)


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True, help="CFBundleVersion")
    parser.add_argument("--macos")
    parser.add_argument("--windows")
    parser.add_argument("--base", help="where the files will be")
    parser.add_argument("--key", help="file with a secret key, for tests")
    parser.add_argument("target")
    args = parser.parse_args()
    by_hand = args.key and sys.platform != "darwin"
    base = args.base or f"{RELEASES}/download/v{args.version}"

    items = []
    # Sparkle takes every file without a system for one of its own.
    for system, path in (("macos", args.macos), ("windows", args.windows)):
        if not path:
            continue
        signature = (
            with_key(path, args.key)[0]
            if by_hand
            else with_sparkle(path, args.key, "-p")
        )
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
      <enclosure sparkle:os="{system}" url={quoteattr(f"{base}/{name}")} length="{os.path.getsize(path)}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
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
    if by_hand:
        signature, length = with_key(args.target, args.key)
        with open(args.target, "a", encoding="utf-8", newline="\n") as file:
            # As sign_update does it.
            file.write(
                f"<!-- sparkle-signatures:\nedSignature: {signature}\n"
                f"length: {length}\n-->\n"
            )
    else:
        with_sparkle(args.target, args.key)


if __name__ == "__main__":
    main()
