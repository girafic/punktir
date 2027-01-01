#!/bin/bash
# Runs inside a container of tool/live/updates.sh: installs the version before
# the updates, the current one, and then the next one as the system does it.
set -uo pipefail
new=/usr/lib/punktir/data/next.txt
failed=0
check() { if eval "$2"; then echo "ok: $1"; else echo "FAILED: $1"; tail -15 /tmp/log.txt; failed=1; fi; }
quiet() { echo "\$ $*" > /tmp/log.txt; "$@" >> /tmp/log.txt 2>&1; }

if [ "$1" = deb ]; then
  export DEBIAN_FRONTEND=noninteractive
  source=/etc/apt/sources.list.d/punktir.sources
  install() { quiet apt-get install -yq "$1"; }
  refresh() { quiet apt-get update -q && ! grep -q "^[WE]:" /tmp/log.txt; }
  update() { quiet apt-get upgrade -yq; }
  remove() { quiet apt-get remove -yq punktir; }
  refresh
elif command -v zypper > /dev/null; then
  source=/etc/zypp/repos.d/punktir.repo
  install() { quiet zypper -n --no-gpg-checks install --allow-unsigned-rpm "$1"; }
  refresh() { quiet zypper -n --gpg-auto-import-keys refresh -f punktir; }
  update() { quiet zypper -n update punktir; }
  remove() { quiet zypper -n remove punktir; }
else
  source=/etc/yum.repos.d/punktir.repo
  install() { quiet dnf install -y "$1"; }
  # It only says so and goes on without that source.
  refresh() { quiet dnf makecache -y --refresh --repo=punktir && ! grep -q "verification error" /tmp/log.txt; }
  update() { quiet dnf upgrade -y --repo=punktir; }
  remove() { quiet dnf remove -y punktir; }
fi

install /before/punktir.$1
check "the version before does not know a source" '[ -e /usr/bin/punktir ] && [ ! -e $source ]'
install "$(ls /out/*.$1)"
check "this one adds it" '[ -e $source ]'
cp $source /tmp/source
sed -i 's|:8123/|:8123/changed/|' $source
check "a changed list is refused" '! refresh'
update
check "and nothing comes from there" '[ ! -e $new ]'
cp /tmp/source $source
check "the right one is not" 'refresh'
check "the next version comes with an update" 'update && [ -e $new ]'
check "and leaves the source alone" '[ -e $source ]'
remove
check "nothing is left" '[ ! -e $source ] && [ ! -e /usr/lib/punktir ] && [ ! -e /usr/share/keyrings/punktir.asc ]'
install "$(ls /out/*.$1)"
check "after that, installing adds it again" '[ -e $source ]'
rm -f $source
install "$(ls /next/*.$1)"
check "whoever removes it does not get it back with an update" '[ -e $new ] && [ ! -e $source ]'
exit $failed
