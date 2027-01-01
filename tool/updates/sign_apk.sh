#!/bin/bash
# Signs the app for Android with the key of all releases, see key.sh:
#
#   ANDROID_KEY=<base64> ANDROID_KEY_PASSWORD=… \
#     bash tool/updates/sign_apk.sh <apk> [apk of an earlier release]
#
# With an earlier one it makes sure that it is the same key. Otherwise Android
# would refuse to put the new version in its place.
set -euo pipefail
file=$1
earlier=${2:-}
tools=$(ls -d "$ANDROID_HOME"/build-tools/*/ | sort -V | tail -1)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

(umask 077 && base64 -d <<< "$ANDROID_KEY" > "$work/key.p12")
"$tools/apksigner" sign --ks "$work/key.p12" --ks-type PKCS12 --ks-key-alias punktir \
  --ks-pass env:ANDROID_KEY_PASSWORD --out "$work/signed.apk" "$file"
"$tools/zipalign" -c 4 "$work/signed.apk"

key_of() { "$tools/apksigner" verify --print-certs "$1" | sed -n 's/.*certificate SHA-256 digest: //p' | head -1; }
key=$(key_of "$work/signed.apk")
[ -n "$key" ]
echo "Signed with $key"
if [ -f "$earlier" ] && [ "$(key_of "$earlier")" != "$key" ]; then
  echo "::error::$earlier has another key: $(key_of "$earlier")"
  exit 1
fi
mv "$work/signed.apk" "$file"
