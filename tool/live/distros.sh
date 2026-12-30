#!/bin/bash
# Installs the packages from out/ on other Linux systems, in containers, and
# starts the app there once:
#
#   bash tool/live/distros.sh [image …]
set -uo pipefail
cd "$(dirname "$0")/../.."

images=("$@")
if [ $# = 0 ]; then
  images=(debian:12 debian:13 ubuntu:22.04 ubuntu:24.04 fedora:latest opensuse/tumbleweed opensuse/leap:16.0)
fi

failed=0
for image in "${images[@]}"; do
  echo "== $image"
  case "$image" in
    debian* | ubuntu*) install="export DEBIAN_FRONTEND=noninteractive; apt-get update -q && apt-get install -yq /out/*.deb && apt-get install -yq xvfb procps" ;;
    fedora*) install="dnf install -yq /out/*.rpm && dnf install -yq xorg-x11-server-Xvfb procps-ng" ;;
    opensuse*) install="zypper -nq --no-gpg-checks install --allow-unsigned-rpm /out/*.rpm && zypper -nq install xorg-x11-server-Xvfb procps" ;;
  esac
  if timeout 400 docker run --rm --quiet -v "$PWD/out:/out:ro" "$image" bash -c "
    ($install) > /tmp/install.txt 2>&1 || { tail -20 /tmp/install.txt; echo 'cannot be installed'; exit 1; }
    LD_LIBRARY_PATH=/usr/lib/punktir/lib ldd /usr/lib/punktir/punktir /usr/lib/punktir/lib/*.so 2> /dev/null | grep 'not found' && exit 1
    grep -q '^application/penpot=.*de.girafic.punktir.desktop' /usr/share/applications/mimeinfo.cache || { echo 'does not open files'; exit 1; }
    grep -q '^application/penpot:.*penpot' /usr/share/mime/globs || { echo 'does not know the files'; exit 1; }
    Xvfb :1 -screen 0 1440x900x24 > /dev/null 2>&1 & sleep 2
    DISPLAY=:1 punktir > /tmp/output.txt 2>&1 & sleep 12
    pgrep -x punktir > /dev/null && echo starts || { cat /tmp/output.txt; echo 'does not start'; exit 1; }
    ls /usr/lib*/libwebkit2gtk-4.1.so.0 /usr/lib/x86_64-linux-gnu/libwebkit2gtk-4.1.so.0 2> /dev/null | sed 's/^/plugins: /'"; then
    echo "ok: $image"
  else
    echo "FAILED: $image"; failed=1
  fi
done
exit $failed
