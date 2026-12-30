#!/bin/bash
# Makes the key that signs every release, once and on the Mac of the one who
# makes them:
#
#   bash tool/updates/key.sh
#
# The secret part stays in the keychain of this Mac, as “Private key for signing
# Sparkle updates”. Without it, nobody can publish an update that installs
# itself any more, so it needs a copy in a safe place:
#
#   bash tool/updates/sparkle.sh generate_keys --account punktir -x key.txt
#
# The public part belongs into the app, and everybody may know it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

# With a key that is there already, it does nothing.
bash "$here/sparkle.sh" generate_keys --account punktir > /dev/null
echo "The public key:"
bash "$here/sparkle.sh" generate_keys --account punktir -p
