#!/bin/bash
# Builds the app with a key of its own, installs it and lets it update itself
# from this machine, first when someone quits it and then with the button:
#
#   bash tool/live/updates.sh windows|macos|linux|android <folder for pictures>
#
# On Linux, the package manager does it. For Android, this only builds both
# versions, tool/live/android_update.py does the rest in the emulator.
#
# The new version is the same app with another number and one file more. It
# replaces what is installed, so it is only for machines that are thrown away
# afterwards.
set -euo pipefail
cd "$(dirname "$0")/../.."
target=$1
pictures=$2
work="$PWD/build/updates"
port=8123
mkdir -p "$work/site" "$pictures"

failed=0
say() { echo "$@"; }
check() { if eval "$2"; then say "ok: $1"; else say "FAILED: $1"; failed=1; fi; }
# Waits up to $1 seconds until the rest is true.
within() { local end=$((SECONDS + $1)); shift; until "$@" > /dev/null 2>&1; do [ $SECONDS -lt $end ] || return 1; sleep 1; done; }

python=$(command -v python3 || command -v python)
"$python" -m venv "$work/python"
[ "$target" = windows ] && python="$work/python/Scripts/python" || python="$work/python/bin/python"
"$python" -m pip install -q cryptography
public=$("$python" - "$work/key" <<'PY'
import base64, sys
from cryptography.hazmat.primitives import serialization as s
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
key = Ed25519PrivateKey.generate()
secret = key.private_bytes(s.Encoding.Raw, s.PrivateFormat.Raw, s.NoEncryption())
open(sys.argv[1], "w").write(base64.b64encode(secret).decode())
print(base64.b64encode(key.public_key().public_bytes(s.Encoding.Raw, s.PublicFormat.Raw)).decode())
PY
)
public=$(tr -d '\r' <<< "$public")
say "The public key: $public"
host=127.0.0.1
# That is how the emulator calls this machine.
[ "$target" = android ] && host=10.0.2.2
feed="http://$host:$port/appcast.xml"
version=$(sed -n 's/^version: *\([0-9.]*\).*/\1/p' pubspec.yaml)
"$python" -m http.server $port --bind 127.0.0.1 --directory "$work/site" > "$work/server.txt" 2>&1 & server=$!
trap 'kill $server || true' EXIT

# What someone sets who wants everything to happen by itself.
settings() {
  "$python" - "$1" "$version" <<'PY'
import datetime, json, os, sys
path, version = sys.argv[1:]
values = json.load(open(path)) if os.path.exists(path) else {}
values.update(installsUpdates=True, latestVersion="99.0.0", seenVersion=version, language="en",
              lookedForUpdates=datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z"))
json.dump(values, open(path, "w"))
PY
}

if [ "$target" = android ]; then
  app=build/app/outputs/flutter-apk/app-release.apk
  build() {
    flutter build apk --release --target-platform android-x64 \
      "--dart-define=UPDATE_KEY=$public" "--dart-define=UPDATE_FEED=$feed" "$@" 2>&1 | tail -20
  }
  bash tool/updates/android_key.sh "$work/android"
  ANDROID_KEY=$(base64 < "$work/android/punktir.p12")
  ANDROID_KEY_PASSWORD=$(cat "$work/android/password.txt")
  export ANDROID_KEY ANDROID_KEY_PASSWORD
  build; cp $app "$work/first.apk"; cp $app "$work/other.apk"
  bash tool/updates/sign_apk.sh "$work/first.apk"
  build --build-name 99.0.0 --build-number 99000; cp $app "$work/site/next.apk"
  check "another key than before is noticed" '! bash tool/updates/sign_apk.sh "$work/site/next.apk" "$work/other.apk"'
  bash tool/updates/sign_apk.sh "$work/site/next.apk" "$work/first.apk"
  "$python" tool/updates/feed.py --version 99.0.0 --build 99000 --android "$work/site/next.apk" \
    --base "http://$host:$port" --key "$work/key" "$work/site/appcast.xml"
  cat "$work/site/appcast.xml"
elif [ "$target" = linux ]; then
  export REPOSITORY="http://$host:$port" CERTIFICATE="$work/punktir.asc"
  "$python" tool/updates/linux.py certificate --key "$work/key" > "$CERTIFICATE"
  flutter build linux --release 2>&1 | tail -30
  rm -rf out && bash tool/pack.sh linux
  echo next > build/pack/punktir/data/next.txt
  mkdir -p "$work/next" "$work/site/deb" "$work/site/rpm" "$work/before"
  bash linux/packaging/build.sh build/pack/punktir 99.0.0 "$work/next"
  # As a release does it, see release.yml, tool/release.sh and packages.yml.
  cp "$work"/next/*.deb "$work/site/deb/"; cp "$work"/next/*.rpm "$work/site/rpm/"
  python3 tool/updates/linux.py pack "$work/next" "$work/lists.tar.gz"
  check "nothing gets out without a signature" '! python3 tool/updates/linux.py unpack "$work/lists.tar.gz" "$CERTIFICATE" "$work/site"'
  "$python" tool/updates/linux.py sign --key "$work/key" "$work/lists.tar.gz"
  python3 tool/updates/linux.py unpack "$work/lists.tar.gz" "$CERTIFICATE" "$work/site"
  # Someone changes what the package managers read.
  cp -r "$work/site" "$work/changed" && mv "$work/changed" "$work/site/changed"
  sed -i 's/^Suite: .*/Suite: changed/' "$work/site/changed/deb/dists/stable/InRelease"
  sed -i 's/<revision>/<revision>1/' "$work/site/changed/rpm/repodata/repomd.xml"
  # The last version that did not know about all this.
  for kind in deb rpm; do
    curl -fsSLo "$work/before/punktir.$kind" \
      "https://github.com/girafic/punktir/releases/download/v0.55.0/punktir-0.55.0-linux-x64.$kind"
  done

  source=/etc/apt/sources.list.d/punktir.sources
  new=/usr/lib/punktir/data/next.txt
  shot() { import -window root "$pictures/$1.png" || true; }
  sudo apt-get install -yq "$work/before/punktir.deb" ./out/*.deb > "$work/install.txt" 2>&1 || cat "$work/install.txt"
  check "the package adds the source" '[ -f $source ]'; cat $source
  Xvfb :78 -screen 0 1600x1000x24 > /dev/null 2>&1 & screen=$!
  export DISPLAY=:78; sleep 2; openbox > /dev/null 2>&1 & sleep 1
  punktir > /dev/null 2>&1 & sleep 10; pkill -x punktir; sleep 2
  settings "$(find "$HOME/.local/share" -name settings.json -path '*unktir*' | head -1)"
  punktir > /dev/null 2>&1 & sleep 10; shot 1-note
  sudo apt-get update -q 2>&1 | grep -v "^Hit\|^Get\|^Ign"
  apt list --upgradable 2> /dev/null | grep punktir || true
  sudo apt-get upgrade -yq > "$work/install.txt" 2>&1 || cat "$work/install.txt"
  check "the system updates it, together with everything else" '[ -f $new ]'
  check "what is open goes on" 'pgrep -x punktir'
  xdotool mousemove 800 500 click 1 key ctrl+t sleep 3 || true; shot 2-after
  pkill -x punktir; sleep 1; punktir > /dev/null 2>&1 & sleep 10; shot 3-again
  check "the new one starts" 'pgrep -x punktir'
  pkill -x punktir; kill $screen || true

  # On every system: from the version before to this one, and then to the next.
  # Whatever someone has changed on the way is refused.
  for image in debian:12 debian:13 ubuntu:22.04 ubuntu:24.04 fedora:latest opensuse/tumbleweed opensuse/leap:16.0; do
    say "== $image"
    case "$image" in
      fedora* | opensuse*) script=rpm ;;
      *) script=deb ;;
    esac
    check "$image" 'timeout 500 docker run --rm --quiet --network host -v "$work/before:/before:ro" -v "$PWD/out:/out:ro" -v "$work/next:/next:ro" \
      -v "$PWD/tool/live/package_updates.sh:/run.sh:ro" "$image" bash /run.sh $script'
  done
  tail -50 "$work/server.txt" > "$pictures/server.txt"
elif [ "$target" = macos ]; then
  plist=macos/Runner/Info.plist
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $public" -c "Set :SUFeedURL $feed" $plist
  flutter build macos --release 2>&1 | tail -30
  git checkout -q $plist
  built=build/macos/Build/Products/Release/Punktir.app
  codesign --verify --deep --strict "$built"
  find "$built/Contents/Frameworks/Sparkle.framework/" -maxdepth 4 | head -30

  # The next version.
  next="$work/Punktir.app"
  rm -rf "$next" && ditto "$built" "$next"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 99.0.0" -c "Set :CFBundleVersion 99000" "$next/Contents/Info.plist"
  echo next > "$next/Contents/Resources/next.txt"
  codesign --force --sign - --entitlements macos/Runner/Release.entitlements "$next"
  bash tool/dmg/build.sh "$next" "$work/site"
  "$python" tool/updates/feed.py --version 99.0.0 --build 99000 --macos "$work/site/punktir-99.0.0-macos.dmg" \
    --base "http://127.0.0.1:$port" --key "$work/key" "$work/site/appcast.xml"
  cat "$work/site/appcast.xml"
  cp "$work/site/appcast.xml" "$pictures/"

  # Every program in the app gets the signature of a release, although nobody
  # vouches for it here.
  PUNKTIR_IDENTITY=- bash tool/dmg/build.sh "$built" "$work/signed"
  hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/image" "$work/signed/punktir-$version-macos.dmg"
  signed() {
    local part inside="$work/image/Punktir.app/Contents/Frameworks/Sparkle.framework/Versions/B"
    codesign --verify --deep --strict "$work/image/Punktir.app" || return 1
    for part in "$work/image/Punktir.app" "$inside" "$inside/Autoupdate" "$inside/Updater.app" "$inside"/XPCServices/*; do
      codesign -d --verbose "$part" 2>&1 | grep "^CodeDirectory" | grep -q runtime || { say "no: $part"; return 1; }
    done
  }
  check "a release signs all of Sparkle too" signed
  codesign -d --entitlements - "$work/image/Punktir.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc" 2>&1 | tail -4
  hdiutil detach -quiet "$work/image" || true

  # The one who publishes makes the key for Android on a Mac too.
  bash tool/updates/android_key.sh "$work/Android key"
  check "Java reads the key for Android" 'keytool -list -storetype PKCS12 -keystore "$work/Android key/punktir.p12" -storepass "$(cat "$work/Android key/password.txt")" | grep -q "^punktir, .*PrivateKeyEntry"'

  app=/Applications/Punktir.app
  data="$HOME/Library/Containers/de.girafic.punktir/Data/Library/Application Support/de.girafic.punktir"
  cp assets/demo.penpot "$work/Home.penpot"
  brew install -q cliclick > /dev/null 2>&1 || true
  shot() { screencapture -x "$pictures/$1.png" || true; }
  quit() { osascript -e 'tell application id "de.girafic.punktir" to quit' || true; }
  runs() { pgrep -x Punktir; }
  gone() { ! pgrep -x Punktir; }
  is_new() { [ -f "$app/Contents/Resources/next.txt" ] && [ "$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" $app/Contents/Info.plist)" = 99.0.0 ]; }
  waits() { pgrep -fl "Sparkle|Autoupdate|Updater.app"; }
  install() { quit; within 20 gone || true; rm -rf "$app"; ditto "$built" "$app"; }
  title() { osascript -e 'tell application "System Events" to tell process "Punktir" to get {name, position, size} of window 1' 2>&1; }
  dump() { log show --last "$1" --style compact --predicate 'process == "Punktir" OR process == "Autoupdate" OR process == "Updater" OR process CONTAINS "Installer"' 2>/dev/null | grep -i "update\|sparkle\|error" | grep -v "com.apple\|Metal\|libCore\|libMobile" | tail -40 || true; }

  install
  open -a "$app"; within 90 test -f "$data/settings.json" || true; sleep 10; shot 0-first; quit; within 20 gone || true
  settings "$data/settings.json"
  open -a "$app" "$work/Home.penpot"
  check "it loads the new version by itself" 'within 150 waits'
  sleep 10; shot 1-loaded; say "$(title)"; waits || true
  check "and leaves the old one alone as long as it runs" '! is_new'
  quit
  check "the new one is there after quitting" 'within 60 is_new'
  sleep 5
  check "and does not start by itself" 'gone'
  dump 5m

  install; settings "$data/settings.json"
  # Nothing is open but the dashboard, and a second window has the file.
  open -a "$app"; sleep 25
  within 120 waits || true
  sleep 5; shot 2-ready; say "$(title)"
  # The note is at the bottom of the sidebar.
  read -r x y w h < <(title | tr -d '{}' | awk -F', ' '{print int($(NF-3)), int($(NF-2)), int($(NF-1)), int($NF)}')
  say "Window: $x $y $w $h"
  open -a "$app" "$work/Home.penpot"; sleep 8; shot 3-file; say "$(title)"
  osascript -e 'tell application "System Events" to keystroke "t" using command down'; sleep 4; shot 4-tab
  cliclick -w 100 "c:$((x + 120)),$((y + h - ${UPDATE_BUTTON:-90}))"; sleep 1; shot 5-restart
  check "the button installs it too" 'within 60 is_new'
  check "and opens the app again" 'within 60 runs'
  sleep 20; shot 6-again; say "$(title)"
  check "with the file from before" 'title | grep -q "Home\|Demo"'
  dump 4m
  quit
  sleep 5
  cp ~/Library/Logs/DiagnosticReports/Punktir* "$pictures/" 2> /dev/null && say "It has crashed." || true
else
  flutter build windows --release "--dart-define=UPDATE_KEY=$public" "--dart-define=UPDATE_FEED=$feed" 2>&1 | tail -30
  rm -rf out && bash tool/pack.sh windows
  setup=$(ls out/*-setup.exe)
  echo next > build/pack/Punktir/data/next.txt
  PATH="$PATH:/c/Program Files (x86)/Inno Setup 6:/c/ProgramData/chocolatey/bin"
  iscc //Qp //DVersion=99.0.0 "//DSource=$(cygpath -aw build/pack/Punktir)" "//O$(cygpath -aw "$work/site")" \
    "$(cygpath -aw windows/installer/punktir.iss)"
  "$python" tool/updates/feed.py --version 99.0.0 --build 99000 --windows "$work/site/punktir-99.0.0-windows-x64-setup.exe" \
    --base "http://127.0.0.1:$port" --key "$work/key" "$work/site/appcast.xml"
  cat "$work/site/appcast.xml"
  cp assets/demo.penpot "$work/Home.penpot"

  win() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/live/windows.ps1 "$@" || true; }
  shot() { win shot "$pictures/$1.png"; }
  titles() { win titles | tr -d '\r'; }
  count() { tasklist //FI "IMAGENAME eq punktir.exe" | grep -ci "punktir.exe" || true; }
  gone() { [ "$(count)" = 0 ]; }
  runs() { [ "$(count)" != 0 ]; }
  quit() { taskkill //IM punktir.exe > /dev/null || true; }
  app="$(cygpath "$LOCALAPPDATA")/Programs/Punktir"
  is_new() { [ -f "$app/data/next.txt" ] && reg query "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall" //s //f 99.0.0 | grep -q DisplayVersion; }
  install() { quit; within 20 gone || true; "$setup" //VERYSILENT //SUPPRESSMSGBOXES //NORESTART; rm -f "$app/data/next.txt"; }
  loaded() { find "$(cygpath "$LOCALAPPDATA")" -path '*updates/punktir-99.0.0-setup.exe' 2> /dev/null | grep .; }

  install
  "$app/punktir.exe" & sleep 12; quit; within 20 gone || true
  data=$(dirname "$(find "$(cygpath "$APPDATA")" -name settings.json -path '*unktir*' 2> /dev/null | head -1)")
  say "settings: $data"
  settings "$(cygpath -m "$data")/settings.json"
  "$app/punktir.exe" "$(cygpath -aw "$work/Home.penpot")" &
  check "it loads the new version by itself" 'within 60 loaded'
  sleep 5; shot 1-loaded; titles
  check "and leaves the old one alone as long as it runs" '! is_new'
  quit; sleep 2; shot 2-quit
  check "the new one is there after quitting" 'within 60 is_new'
  sleep 8
  check "and does not start by itself" 'gone'

  # Someone opens it while the installer works.
  install
  "$app/punktir.exe" & sleep 12; quit; within 20 gone
  "$app/punktir.exe" & sleep 1; shot 3-meanwhile
  check "a start in between does not get in the way" 'within 60 is_new'
  check "and the app opens after that" 'within 30 runs'
  cp "$(cygpath "$LOCALAPPDATA")"/Temp/Setup\ Log*.txt "$pictures/" || true
  sleep 12; shot 4-after; titles; quit; within 20 gone || true; sleep 15

  # Changed after it has been checked.
  install
  printf x | dd of="$(loaded | head -1)" bs=1 seek=100000 conv=notrunc 2> /dev/null
  settings "$(cygpath -m "$data")/settings.json"
  mv "$work/site/appcast.xml" "$work/"
  "$app/punktir.exe" & sleep 12; quit; within 20 gone || true; sleep 15
  check "a damaged installer does not start" '! is_new'
  mv "$work/appcast.xml" "$work/site/"

  # Two windows, and the button.
  "$app/punktir.exe" "$(cygpath -aw "$work/Home.penpot")" & sleep 12
  "$app/punktir.exe" & sleep 12; shot 5-two; titles
  check "there are two windows" '[ "$(count)" = 2 ]'
  within 60 loaded || true; sleep 3; shot 6-ready
  # “Restart now”, in the window that comes up on this small screen.
  win click 217 577; sleep 2; shot 7-restart
  check "the button installs it too" 'within 60 is_new'
  sleep 2; shot 8-installed
  check "and opens the app again" 'within 60 runs'
  sleep 15; shot 9-again; titles
  check "with the file from before" 'titles | grep -q "Home\|Demo"'
  taskkill //IM punktir.exe //F > /dev/null 2>&1 || true
  cat "$work/server.txt"
fi
exit $failed
