#!/bin/bash
# Packs the app for macOS into a disk image. If there is a Developer ID in the
# keychain, it signs both and lets Apple check them, so that they open on other
# Macs without a warning.
#
#   bash tool/dmg/build.sh ~/Downloads/punktir-0.50.0-macos.dmg
#
# It takes a .dmg, .zip or .app and puts punktir-<version>-macos.dmg beside it,
# or into the folder that is given second. For signing you need, once:
# - the certificate “Developer ID Application” (Xcode > Settings > Accounts >
#   Manage Certificates)
# - xcrun notarytool store-credentials punktir
#
# For a release, tool/release.sh does this and everything else.
set -euo pipefail

source=${1:?Which app? For example ~/Downloads/punktir-0.50.0-macos.dmg}
target=${2:-$(dirname "$source")}
here=$(cd "$(dirname "$0")" && pwd)
rights="$here/../../macos/Runner/Release.entitlements"

work=$(mktemp -d)
mounted=
finish() {
  if [ -n "$mounted" ]; then hdiutil detach -quiet "$mounted" || true; fi
  rm -rf "$work"
}
trap finish EXIT

app="$work/Punktir.app"
case "$source" in
  *.dmg)
    mounted="$work/image"
    hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mounted" "$source"
    ditto "$mounted/Punktir.app" "$app"
    hdiutil detach -quiet "$mounted"
    mounted= ;;
  *.zip) ditto -x -k "$source" "$work" ;;
  *) ditto "$source" "$app" ;;
esac
xattr -cr "$app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
image="$work/punktir-$version-macos.dmg"

# The number of the certificate, there may be an older one with the same name.
found=$(security find-identity -v -p codesigning | grep "Developer ID Application: " | head -1 || true)
identity=$(awk '{print $2}' <<< "$found")
stamp=--timestamp
# Only to try whether everything gets its signature, Apple does not see it then.
if [ "${PUNKTIR_IDENTITY:-}" = - ]; then
  found=") nobody"
  identity=-
  stamp=--timestamp=none
fi

# Apple looks at what is in the file, stapler attaches the answer. It fails if
# Apple has refused.
check() {
  if [ "$identity" = - ]; then return; fi
  xcrun notarytool submit "$1" --keychain-profile punktir --wait
  xcrun stapler staple "$2"
}

if [ -n "$identity" ]; then
  echo "Signing with ${found#*) }"
  # From the inside out, the signature of the app covers the ones in it.
  sign() { codesign --force "$stamp" --options runtime --sign "$identity" "$@"; }
  sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
  # Versions before 0.55.0 do not have it.
  if [ -d "$sparkle" ]; then
    sign "$sparkle/XPCServices/Installer.xpc"
    sign --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
    sign "$sparkle/Autoupdate"
    sign "$sparkle/Updater.app"
  fi
  for part in "$app"/Contents/Frameworks/*; do
    if [ -e "$part" ]; then sign "$part"; fi
  done
  sign --entitlements "$rights" "$app"
  codesign --verify --deep --strict "$app"
  ditto -c -k --keepParent "$app" "$work/check.zip"
  check "$work/check.zip" "$app"
fi

python3 -m venv "$work/python"
"$work/python/bin/pip" install --quiet --disable-pip-version-check "dmgbuild>=1.6.5,<3"
"$work/python/bin/dmgbuild" -s "$here/settings.py" \
  -D app="$app" -D background="$here/background.png" Punktir "$image" > "$work/log.txt" ||
  { cat "$work/log.txt"; exit 1; }

if [ -n "$identity" ]; then
  codesign "$stamp" --sign "$identity" "$image"
  check "$image" "$image"
  [ "$identity" = - ] || spctl --assess --type open --context context:primary-signature --verbose=2 "$image"
fi

mkdir -p "$target"
mv "$image" "$target/"
echo "Done: $target/punktir-$version-macos.dmg"

if [ "$identity" = - ]; then echo "NOT SIGNED: this was only a try."; fi
if [ -z "$identity" ]; then
  echo "NOT SIGNED: there is no certificate “Developer ID Application” in the keychain."
fi
