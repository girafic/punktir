#!/bin/bash
# Packs the finished app into out/, for .github/workflows/build.yml:
#
#   flutter build linux --release && bash tool/pack.sh linux
#
# Linux needs dpkg-dev and rpm, Windows Inno Setup.
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(sed -n 's/^version: *\([0-9.]*\).*/\1/p' pubspec.yaml)
mkdir -p out build/pack
notices() { gzip -dc < "$1/flutter_assets/NOTICES.Z" > "$2/LICENSES.txt"; }

case "$1" in
  android)
    cp build/app/outputs/flutter-apk/app-release.apk "out/punktir-$version-android.apk" ;;
  linux)
    app=build/pack/punktir
    rm -rf "$app" && cp -r build/linux/x64/release/bundle "$app"
    notices "$app/data" "$app"
    tar czf "out/punktir-$version-linux-x64.tar.gz" -C build/pack punktir
    bash linux/packaging/build.sh "$app" "$version" out ;;
  windows)
    app=build/pack/Punktir
    rm -rf "$app" && cp -r build/windows/x64/runner/Release "$app"
    notices "$app/data" "$app"
    (cd build/pack && 7z a -bso0 "../../out/punktir-$version-windows-x64.zip" Punktir)
    PATH="$PATH:/c/Program Files (x86)/Inno Setup 6:/c/ProgramData/chocolatey/bin"
    iscc //Qp "//DVersion=$version" "//DSource=$(cygpath -aw "$app")" "//O$(cygpath -aw out)" \
      "$(cygpath -aw windows/installer/punktir.iss)" ;;
  macos)
    app=build/macos/Build/Products/Release/Punktir.app
    codesign --verify --deep --strict "$app"
    bash tool/dmg/build.sh "$app" out ;;
esac
ls -l out
