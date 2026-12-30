#!/bin/bash
# Runs one of the programs that come with Sparkle, on a Mac:
#
#   bash tool/updates/sparkle.sh generate_keys --account punktir
#   bash tool/updates/sparkle.sh sign_update --account punktir <file>
#
# It loads them the first time, always the same version, and checks them.
set -euo pipefail
version=2.11.2
sum=5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528
folder="$HOME/Library/Caches/punktir-sparkle-$version"

if [ ! -x "$folder/bin/sign_update" ]; then
  mkdir -p "$folder"
  curl -fsSL -o "$folder/sparkle.tar.xz" \
    "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz"
  echo "$sum  $folder/sparkle.tar.xz" | shasum -a 256 -c - >&2
  tar -xJf "$folder/sparkle.tar.xz" -C "$folder" ./bin
  rm "$folder/sparkle.tar.xz"
fi
program=$1
shift
exec "$folder/bin/$program" "$@"
