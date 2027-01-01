#!/bin/bash
# Packs the app for Linux as .deb (Debian, Ubuntu, Mint …) and .rpm (Fedora,
# openSUSE …). They add it to the menu and open .penpot files with it.
#
#   bash linux/packaging/build.sh build/linux/x64/release/bundle 0.53.0 out
#
# Needs dpkg-dev and rpm. What the app requires of the system comes from its
# programs, so build it on the oldest system that it should run on.
#
# The packages tell apt, dnf or zypper where to get new versions. What comes from
# there has to be signed with the key that belongs to punktir.asc. Without that
# file, they do not do it. REPOSITORY and CERTIFICATE are only for tests.
set -euo pipefail

bundle=$(cd "${1:?Which folder has the finished app?}" && pwd)
version=${2:?Which version?}
mkdir -p "${3:?Where to?}"
out=$(cd "$3" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
id=de.girafic.punktir
repository=${REPOSITORY:-https://girafic.github.io/punktir}
certificate=${CERTIFICATE:-$here/punktir.asc}
# The first version that knew about it.
since=0.56.0

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root="$work/root"

mkdir -p "$root/usr/bin" "$root/usr/lib"
cp -r "$bundle" "$root/usr/lib/punktir"
rm -f "$root/usr/lib/punktir/LICENSES.txt"
ln -s ../lib/punktir/punktir "$root/usr/bin/punktir"
install -Dm644 "$here/$id.desktop" "$root/usr/share/applications/$id.desktop"
install -Dm644 "$here/$id.xml" "$root/usr/share/mime/packages/$id.xml"
mkdir -p "$root/usr/share/metainfo"
sed "s/@VERSION@/$version/g; s/@DATE@/$(date -u +%F)/" "$here/$id.metainfo.xml" \
  > "$root/usr/share/metainfo/$id.metainfo.xml"
for icon in "$here"/icons/*.png; do
  size=$(basename "$icon" .png)
  install -Dm644 "$icon" "$root/usr/share/icons/hicolor/${size}x$size/apps/$id.png"
done
install -Dm644 "$here/../../tool/icon/icon.svg" "$root/usr/share/icons/hicolor/scalable/apps/$id.svg"

# Comes with a package for Android and wants Java. Nothing here uses it.
rm -f "$root/usr/lib/punktir/lib/libdartjni.so"

# The licenses of everything inside, after the one of the app.
{
  echo "Punktir, https://github.com/girafic/punktir"
  echo
  cat "$here/../../LICENSE"
  echo
  echo "--------------------------------------------------------------------------------"
  echo "Punktir contains other works:"
  echo
  gzip -dc < "$bundle/data/flutter_assets/NOTICES.Z"
} > "$work/copyright"

if [ -f "$certificate" ]; then
  install -Dm644 "$certificate" "$root/usr/share/keyrings/punktir.asc"
else
  echo "There is no $certificate, so the packages will not get updates."
  certificate=
fi

find "$root" -type d -exec chmod 755 {} +
find "$root" -type f -exec chmod 644 {} +
chmod 755 "$root/usr/lib/punktir/punktir"

# --- .deb ---------------------------------------------------------------------

deb="$work/deb"
cp -a "$root" "$deb"
install -Dm644 "$work/copyright" "$deb/usr/share/doc/punktir/copyright"
mkdir -p "$deb/DEBIAN" "$work/debian"
echo "Source: punktir" > "$work/debian/control"
needs=$(cd "$work" && dpkg-shlibdeps -O --ignore-missing-info \
  -l"$deb/usr/lib/punktir/lib" -e"$deb/usr/lib/punktir/punktir" \
  $(find "$deb/usr/lib/punktir/lib" -name '*.so*' ! -name libapp.so -printf '-e%p ') \
  2> "$work/shlibs.txt" | sed -n 's/^shlibs:Depends=//p') || { cat "$work/shlibs.txt"; exit 1; }
[ -n "$needs" ] || { cat "$work/shlibs.txt"; exit 1; }
cat > "$deb/DEBIAN/control" <<CONTROL
Package: punktir
Version: $version
Architecture: amd64
Maintainer: girafic <1187276+girafic@users.noreply.github.com>
Installed-Size: $(du -ks "$deb/usr" | cut -f1)
Depends: $needs, desktop-file-utils, shared-mime-info
Recommends: libwebkit2gtk-4.1-0, libgl1, libegl1, xdg-utils
Section: graphics
Priority: optional
Homepage: https://github.com/girafic/punktir
Description: Native editor for Penpot files
 Punktir opens, edits and saves the files of Penpot, the open design tool. It
 works offline on your device, or connected to a Penpot server together with
 others. Plugins need WebKitGTK.
CONTROL
if [ -n "$certificate" ]; then
  # Only once. Whoever removes the file or turns it off does not get it back.
  cat > "$deb/DEBIAN/preinst" <<SCRIPT
#!/bin/sh
set -e
if [ "\$1" = install ] || { [ "\$1" = upgrade ] && dpkg --compare-versions "\$2" lt $since; }; then
  cat > /etc/apt/sources.list.d/punktir.sources <<SOURCE
# New versions of Punktir, signed by the one who makes it. This file belongs to
# the package and goes with it. “Enabled: no” stops the updates.
Enabled: yes
Types: deb
URIs: $repository/deb
Suites: stable
Components: main
Architectures: amd64
Signed-By: /usr/share/keyrings/punktir.asc
SOURCE
fi
SCRIPT
  cat > "$deb/DEBIAN/postrm" <<'SCRIPT'
#!/bin/sh
set -e
case "$1" in
  remove | purge | abort-install) rm -f /etc/apt/sources.list.d/punktir.sources ;;
esac
SCRIPT
  chmod 755 "$deb/DEBIAN/preinst" "$deb/DEBIAN/postrm"
fi
# xz, because older versions of Debian cannot read anything newer.
dpkg-deb --root-owner-group -Zxz --build "$deb" "$out/punktir-$version-linux-x64.deb"

# --- .rpm ---------------------------------------------------------------------

if [ -n "$certificate" ]; then
  # Both check the list and, with the checksums in it, the packages.
  source() {
    cat <<SOURCE
# New versions of Punktir, signed by the one who makes it. This file belongs to
# the package and goes with it. “enabled=0” stops the updates.
[punktir]
name=Punktir
baseurl=$repository/rpm/
enabled=1
repo_gpgcheck=1
gpgkey=file:///usr/share/keyrings/punktir.asc
SOURCE
  }
  mkdir -p "$root/usr/share/punktir"
  { source; printf 'gpgcheck=0\nmetadata_expire=6h\n'; } > "$root/usr/share/punktir/dnf.repo"
  { source; printf 'gpgcheck=1\npkg_gpgcheck=0\nautorefresh=1\ntype=rpm-md\n'; } > "$root/usr/share/punktir/zypper.repo"
  chmod 644 "$root"/usr/share/punktir/*.repo
fi
cp "$work/copyright" "$root/LICENSES.txt"
# rpm only looks into programs and libraries that can be executed.
chmod 755 "$root"/usr/lib/punktir/lib/*.so
rpmbuild -bb --quiet --define "_topdir $work/rpm" --define "_rpmdir $work/rpms" \
  --define "app_version $version" --define "app_root $root" --define "app_since $since" \
  ${certificate:+--with updates} --target x86_64 \
  "$here/punktir.spec"
cp "$work"/rpms/x86_64/*.rpm "$out/punktir-$version-linux-x64.rpm"

ls -l "$out"/punktir-"$version"-linux-x64.{deb,rpm}
