#!/bin/bash
# Makes the keys that sign every release, once and on the Mac of the one who
# makes them:
#
#   bash tool/updates/key.sh [folder for the Android key]
#
# There are two. What is there already stays as it is, so it can run again.
#
# 1. The key for updates on macOS, Windows and Linux. The secret part stays in
#    the keychain of this Mac, as “Private key for signing Sparkle updates”. The
#    public one belongs into the app, and everybody may know it. A copy:
#
#      bash tool/updates/sparkle.sh generate_keys --account punktir -x key.txt
#
# 2. The key for Android. Android only replaces an app with one that has the
#    same key. GitHub signs with it when it prepares a release, so it is among
#    the secrets of the repository, and in the folder “Punktir Android key”.
#
# Without them, nobody can publish an update for installed apps any more. Keep
# copies of both in a safe place.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=girafic/punktir
folder=${1:-$HOME/Documents/Punktir Android key}

# With a key that is there already, it does nothing.
bash "$here/sparkle.sh" generate_keys --account punktir > /dev/null
echo "The public key:"
bash "$here/sparkle.sh" generate_keys --account punktir -p

# The same key, in the way the package managers of Linux want it.
certificate=$(cd "$here/../../linux/packaging" && pwd)/punktir.asc
python3 "$here/linux.py" certificate > "$certificate.new"
if cmp -s "$certificate" "$certificate.new"; then
  rm "$certificate.new"
else
  mv "$certificate.new" "$certificate"
  echo "For Linux, this belongs into the repository: $certificate"
fi

echo
online=
if command -v gh > /dev/null && gh auth status > /dev/null 2>&1; then online=yes; fi
if [ -n "$online" ] && gh secret list -R $repo | grep -q '^ANDROID_KEY[[:space:]]'; then
  echo "GitHub has the key for Android already."
else
  [ -f "$folder/punktir.p12" ] || bash "$here/android_key.sh" "$folder"
  echo "The key for Android, keep a copy of this folder in a safe place: $folder"
  if [ -n "$online" ]; then
    base64 < "$folder/punktir.p12" | gh secret set ANDROID_KEY -R $repo
    gh secret set ANDROID_KEY_PASSWORD -R $repo < "$folder/password.txt"
  else
    cat <<TEXT
Without the program gh, add two secrets on
https://github.com/$repo/settings/secrets/actions/new
  ANDROID_KEY           what this copies: base64 < "$folder/punktir.p12" | pbcopy
  ANDROID_KEY_PASSWORD  what is in password.txt
TEXT
  fi
fi

echo
# From there, Linux gets new versions, see .github/workflows/packages.yml.
if [ -n "$online" ]; then
  gh api "repos/$repo/pages" --silent 2> /dev/null ||
    gh api -X POST "repos/$repo/pages" -f build_type=workflow --silent
  echo "GitHub Pages is on."
else
  echo "On https://github.com/$repo/settings/pages, choose “GitHub Actions” as the source."
fi
