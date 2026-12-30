#!/bin/bash
# Installs what tool/pack.sh has put into out/, opens files the way the file
# manager does, and removes it again:
#
#   bash tool/live/packages.sh linux|windows [folder for pictures]
#
# It installs and removes programs, so it is only for machines that are thrown
# away afterwards.
set -euo pipefail
cd "$(dirname "$0")/../.."
# With a session bus of its own that ends together with this script.
if [ "$1" = linux ] && [ -z "${PUNKTIR_SESSION:-}" ]; then
  PUNKTIR_SESSION=1 exec dbus-run-session -- bash tool/live/packages.sh "$@"
fi

pictures=${2:-}
work=$(mktemp -d)
failed=0
check() { if eval "$2"; then echo "ok: $1"; else echo "FAILED: $1"; failed=1; fi; }

# Two files that can be told apart by the title of the window.
python=$(command -v python3 || command -v python)
"$python" - assets/demo.penpot "$work" <<'PY'
import sys, zipfile
source, folder = sys.argv[1:]
for name in ("First", "Second file"):
    with zipfile.ZipFile(source) as old, zipfile.ZipFile(f"{folder}/{name}.penpot", "w", zipfile.ZIP_DEFLATED) as new:
        for entry in old.namelist():
            data = old.read(entry)
            if entry.count("/") < 2 and entry.endswith(".json"):
                for gap in (b"", b" "):
                    data = data.replace(b'"name":' + gap + b'"Demo"', b'"name": "' + name.encode() + b'"')
            new.writestr(entry, data)
PY

case "$1" in
  linux)
    type_of() { gio info -a standard::content-type "$1" | sed -n 's/.*content-type: //p'; }
    shot() { [ -z "$pictures" ] || import -window root "$pictures/$1.png" || true; }
    sudo apt-get install -yq ./out/*.deb
    check "the file is known" '[ "$(type_of "$work/First.penpot")" = application/penpot ]'
    check "the app opens it" 'gio mime application/penpot | grep -q de.girafic.punktir.desktop'
    check "the entry in the menu is right" 'desktop-file-validate /usr/share/applications/de.girafic.punktir.desktop'
    if command -v appstreamcli > /dev/null; then
      check "app stores can read it" 'appstreamcli validate --no-net /usr/share/metainfo/de.girafic.punktir.metainfo.xml'
    fi
    # Whatever keeps the output open would keep the caller waiting.
    Xvfb :78 -screen 0 1600x1000x24 > /dev/null 2>&1 & screen=$!
    export DISPLAY=:78; sleep 2; openbox > /dev/null 2>&1 & sleep 1
    open_file() { timeout 60 gio open "$1" > /dev/null 2>&1; }
    count() { pgrep -x punktir | wc -l; }
    open_file "$work/First.penpot"; sleep 12; shot 1-first
    check "it opens" 'wmctrl -l | grep -q "First – Punktir"'
    open_file "$work/Second file.penpot"; sleep 5; shot 2-second
    check "the next one opens in the same window" '[ "$(count)" = 1 ] && wmctrl -l | grep -q "Second file – Punktir"'
    # A relative path, and a file that is open already.
    (cd "$work" && timeout 20 punktir First.penpot); sleep 3; shot 3-again
    check "one that is open comes to the front" '[ "$(count)" = 1 ] && wmctrl -l | grep -q "First – Punktir"'
    # A second window, used last. When it closes, the first one goes on.
    punktir > /dev/null 2>&1 & sleep 10
    check "without a file there is another window" '[ "$(count)" = 2 ]'
    open_file "$work/Second file.penpot"; sleep 5; shot 4-other
    check "files go to the window used last" '[ "$(wmctrl -l | grep -c "Second file – Punktir")" = 1 ] && [ "$(wmctrl -l | grep -c "First – Punktir")" = 1 ]'
    kill "$(pgrep -nx punktir)"; sleep 2
    open_file "$work/Second file.penpot"; sleep 5; shot 5-back
    check "after that to the one that is left" '[ "$(count)" = 1 ] && wmctrl -l | grep -q "Second file – Punktir"'
    wmctrl -l; pkill -x punktir || true; kill $screen || true
    sudo apt-get remove -yq punktir
    check "nothing is left" '[ ! -e /usr/lib/punktir ] && [ ! -e /usr/bin/punktir ] && [ "$(type_of "$work/First.penpot")" != application/penpot ]' ;;
  windows)
    win() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/live/windows.ps1 "$@" || true; }
    shot() { [ -z "$pictures" ] || win shot "$pictures/$1.png"; }
    titles() { win titles | tr -d '\r'; }
    count() { tasklist //FI "IMAGENAME eq punktir.exe" | grep -ci "punktir.exe" || true; }
    opens() { powershell -NoProfile -Command "Invoke-Item -LiteralPath '$(cygpath -aw "$1")'"; }
    setup=$(ls out/*-setup.exe)
    app="$(cygpath "$LOCALAPPDATA")/Programs/Punktir"
    if [ -n "$pictures" ]; then
      "$setup" //SP- & sleep 8; shot 0-setup-1
      win key '{ENTER}'; sleep 2; shot 0-setup-2
      win key '{ENTER}'; sleep 2; shot 0-setup-3
      win key '{ENTER}'; sleep 25; shot 0-setup-4
      win key ' '; win key '{ENTER}'; sleep 14; shot 0-setup-5
      taskkill //IM punktir.exe //F || true; taskkill //FI "IMAGENAME eq punktir*setup*" //F || true; sleep 2
    fi
    "$setup" //VERYSILENT //SUPPRESSMSGBOXES //NORESTART "//LOG=$(cygpath -aw "$work/setup.txt")" || { cat "$work/setup.txt"; exit 1; }
    check "it is installed" '[ -f "$app/punktir.exe" ] && [ -f "$app/data/app.so" ]'
    check "it is in the Start menu" '[ -f "$(cygpath "$APPDATA")/Microsoft/Windows/Start Menu/Programs/Punktir.lnk" ]'
    check "it can be removed in the settings" 'reg query "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall" //s //f Punktir | grep -q DisplayName'
    opens "$work/First.penpot"; sleep 14; shot 1-first
    check "a double click opens the file" 'titles | grep -q "First . Punktir\|First.*Punktir"'
    opens "$work/Second file.penpot"; sleep 6; shot 2-second
    check "the next one opens in the same window" '[ "$(count)" = 1 ] && titles | grep -q "Second file.*Punktir"'
    opens "$work/First.penpot"; sleep 4; shot 3-again
    check "one that is open comes to the front" '[ "$(count)" = 1 ] && titles | grep -q "First.*Punktir"'
    check "no update while it runs" '! "$setup" //VERYSILENT //SUPPRESSMSGBOXES //NORESTART'
    taskkill //IM punktir.exe //F || true; sleep 2
    # Several at once: Explorer starts the app once for each.
    "$app/punktir.exe" "$(cygpath -aw "$work/First.penpot")" & "$app/punktir.exe" "$(cygpath -aw "$work/Second file.penpot")" &
    sleep 18; shot 4-both; titles
    check "several at once share a window" '[ "$(count)" = 1 ]'
    taskkill //IM punktir.exe //F || true; sleep 2
    touch "$app/data/old.txt"
    check "an update installs over it" '"$setup" //VERYSILENT //SUPPRESSMSGBOXES //NORESTART && [ ! -e "$app/data/old.txt" ]'
    "$app/unins000.exe" //VERYSILENT //SUPPRESSMSGBOXES //NORESTART || true; sleep 5
    check "nothing is left" '[ ! -e "$app/punktir.exe" ] && ! reg query "HKCU\\Software\\Classes\\.penpot" > /dev/null 2>&1 && ! reg query "HKCU\\Software\\Classes\\Punktir.penpot" > /dev/null 2>&1' ;;
esac
exit $failed
