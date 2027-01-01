#!/bin/bash
# Makes the key for Android, punktir.p12, and a password for it. See key.sh.
#
#   bash tool/updates/android_key.sh <folder>
set -euo pipefail
folder=$1
umask 077
mkdir -p "$folder"
openssl rand -hex 24 | tr -d '\n' > "$folder/password.txt"
openssl req -x509 -newkey rsa:4096 -sha256 -nodes -days 20000 -subj "/O=girafic/CN=Punktir" \
  -keyout "$folder/key.pem" -out "$folder/certificate.pem" 2> /dev/null
# Java does not know everything that openssl would take by itself.
openssl pkcs12 -export -name punktir -inkey "$folder/key.pem" -in "$folder/certificate.pem" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES \
  -passout "file:$folder/password.txt" -out "$folder/punktir.p12"
rm "$folder/key.pem" "$folder/certificate.pem"
