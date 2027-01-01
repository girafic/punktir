#!/bin/bash
# Signs the draft of a release, on the Mac of the one who publishes it:
#
#   bash tool/release.sh 0.56.0
#
# It loads what has to be signed from the draft, signs it, and puts it back with
# the program gh (https://cli.github.com). Nothing gets public, that is a button
# on the page of the draft.
#
# Without gh, put punktir-<version>-macos.dmg, -windows-x64-setup.exe,
# -android.apk and -linux-repository.tar.gz from the draft into a folder and give
# it second. What is in “signed” then goes into the draft, instead of the files
# with the same names.
#
# What you need once: the keys from tool/updates/key.sh, and what
# tool/dmg/build.sh says.
set -euo pipefail
version=${1:?Which version? For example 0.56.0}
folder=${2:-}
here=$(cd "$(dirname "$0")" && pwd)
repo=girafic/punktir
stop() { echo "$@" >&2; exit 1; }

is=$(sed -n 's/^version: *//p' "$here/../pubspec.yaml")
[ "${is%+*}" = "$version" ] || stop "This folder has version ${is%+*}. Get the one that belongs to $version first, with git pull."
security find-identity -v -p codesigning | grep -q "Developer ID Application: " ||
  stop "There is no certificate “Developer ID Application” in the keychain, see tool/dmg/build.sh."
# Installed apps only take what is signed with the key they know.
key=$(bash "$here/updates/sparkle.sh" generate_keys --account punktir -p)
grep -qF "'$key'" "$here/../lib/platform/update_feed.dart" ||
  stop "The key in the keychain is not the one that the app knows, see tool/updates/key.sh."

if [ -z "$folder" ]; then
  command -v gh > /dev/null || stop "This needs gh, or a folder with the files. The beginning of this script says which."
  [ "$(gh release view "v$version" -R $repo --json isDraft --jq .isDraft)" = true ] ||
    stop "$version is public already."
  folder="$HOME/Downloads/Punktir $version"
  mkdir -p "$folder"
  gh release download "v$version" -R $repo -D "$folder" --clobber \
    -p '*-macos.dmg' -p '*-setup.exe' -p '*-android.apk' -p '*-linux-repository.tar.gz'
  upload=yes
fi
name="punktir-$version"
for file in macos.dmg windows-x64-setup.exe android.apk linux-repository.tar.gz; do
  [ -f "$folder/$name-$file" ] || stop "$folder/$name-$file is missing."
done

signed="$folder/signed"
rm -rf "$signed"
mkdir "$signed"
bash "$here/dmg/build.sh" "$folder/$name-macos.dmg" "$signed"
cp "$folder/$name-linux-repository.tar.gz" "$signed/"
python3 "$here/updates/linux.py" sign "$signed/$name-linux-repository.tar.gz"
python3 "$here/updates/feed.py" --version "$version" --build "${is#*+}" \
  --macos "$signed/$name-macos.dmg" --windows "$folder/$name-windows-x64-setup.exe" \
  --android "$folder/$name-android.apk" "$signed/appcast.xml"

if [ -n "${upload:-}" ]; then
  gh release upload "v$version" -R $repo --clobber "$signed"/*
  echo "Done. Read the draft and publish it: https://github.com/$repo/releases"
else
  echo "Done. These go into the draft: $signed"
fi
