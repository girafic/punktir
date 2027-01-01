#!/usr/bin/env python3
"""Operates the finished app on an Android emulator, for .github/workflows/live.yml.

Opens a file through the dialog of the system, draws, saves it where it is,
saves another one under a new name, exports, and opens the file again after a
restart. Then other apps open files with it. Pictures and what happened go to build/live/.
"""

import json
import re
import sys
import time
import zipfile

from emulator import APP, FOLDER, adb, check, checksum, choose, finish, install, menu, nodes, say, shell, shot, size, start, tap

R = "46"


def draw(dx=0):
    """A rectangle in the lower half of the canvas."""
    shell(f"input keyevent {R}")
    time.sleep(1)
    x, y = width // 2 + dx, height * 3 // 4
    shell(f"input swipe {x} {y} {x + 160} {y + 110} 700")
    time.sleep(2)


install(sys.argv[1])
start()
width, height = (
    int(n) for n in re.findall(r"(\d+)x(\d+)", shell("dumpsys window displays | grep -m1 cur="))[0]
)
say(f"screen {width}x{height}")
shot("1-start")
say(f"start: {[text[:40] for text, _ in nodes()][:40]}")
check("starts", bool(shell(f"pidof {APP}").strip()))

before = checksum("Work.penpot")
tap("Open file", wait=4)
shot("2-choose")
check("offers the file", choose("Work.penpot"))
shot("3-opened")
draw()
shot("4-drawn")
menu("Save", wait=8)
shot("5-saved")
check("saves where the file is", checksum("Work.penpot") not in ("", before))

menu("Save as")
shot("6-save-as")
tap("Save", wait=8)
listing = shell(f"ls -l {FOLDER}")
say(listing.strip())
names = re.findall(r"(\S+\.penpot)", listing)
check("saves under a new name", len(names) == 2 and all(size(n) > 1000 for n in names))

menu("Export boards as PDF")
tap("Export", wait=15)
shot("7-export")
tap("Save", wait=8)
listing = shell(f"ls -l {FOLDER}")
say(listing.strip())
check("exports", any(size(n) > 1000 for n in re.findall(r"(\S+\.pdf)", listing)))
shot("8-exported")

shell(f"am force-stop {APP}")
time.sleep(2)
start()
shot("9-restart")
check("opens it again after a restart", tap("Work.penpot", wait=8))
shot("10-again")

# --- From other apps ----------------------------------------------------------


def address(name):
    """Of a file in the downloads, for other apps."""
    listing = shell("content query --uri content://media/external/downloads --projection _id:_display_name:mime_type")
    say(next((line for line in listing.splitlines() if f"_display_name={name}," in line), f"no {name}"))
    found = re.search(rf"_id=(\d+), _display_name={re.escape(name)},", listing)
    return f"content://media/external/downloads/{found[1]}" if found else ""


def windows():
    """How often the app is there. A second one would not know what is open here."""
    text = shell("dumpsys activity activities")
    return len(set(re.findall(rf"ActivityRecord\{{(\w+) u0 {re.escape(APP)}/", text)))


def shows(*words):
    """What stands on the screen, in the app."""
    text = " ".join(label for label, _ in nodes())
    return all(word in text for word in words)


def named(source, target):
    """The demo with another name inside, to tell them apart."""
    with zipfile.ZipFile("assets/demo.penpot") as old, zipfile.ZipFile(source, "w", zipfile.ZIP_DEFLATED) as new:
        for entry in old.namelist():
            data = old.read(entry)
            if entry == "manifest.json" or re.fullmatch(r"files/[^/]+\.json", entry):
                data = data.replace(b'"Demo"', json.dumps(target).encode())
            new.writestr(entry, data)


# As the browser of Android names a download from Penpot, and as files come from
# a mail.
named("build/Tapped.penpot", "Tapped")
named("build/Loaded.penpot.zip", "Loaded")
named("build/Shared.penpot", "Shared")
with zipfile.ZipFile("build/Photos.zip", "w") as other:
    other.writestr("cat.txt", "Miau")
for file in ("Tapped.penpot", "Loaded.penpot.zip", "Shared.penpot", "Photos.zip"):
    adb("push", f"build/{file}", f"{FOLDER}/{file}")
shell("content call --uri content://media --method scan_volume --arg external_primary")
time.sleep(5)

GRANT = "--grant-read-uri-permission"
VIEW = f"am start -W -a android.intent.action.VIEW {GRANT}"

# The app is running and has a file open. Someone taps another one in “Files”.
shell("am start -W -a android.intent.action.VIEW_DOWNLOADS")
time.sleep(6)
shot("11-files")
before = checksum("Tapped.penpot")
tap("Tapped.penpot", wait=6)
shot("12-tapped")
# There may be a question which app it should be.
if any("Just once" in label for label, _ in nodes()):
    tap("Punktir", wait=2, tries=1)
    tap("Just once", wait=6, tries=1)
time.sleep(6)
shot("13-opened")
check("opens what someone taps in the app for files", shows("Tapped"))
check("there is only one of it", windows() == 1)
draw()
menu("Save", wait=8)
shot("14-saved")
say(f"saved in place: {checksum('Tapped.penpot') != before}")
if checksum("Tapped.penpot") == before:
    # That app has only allowed to read it.
    check("or asks where to save it", shows("Save"))
    shell("input keyevent KEYCODE_BACK")
    time.sleep(2)

# The app is not running. The download says that it is a ZIP.
shell(f"am force-stop {APP}")
time.sleep(2)
say(shell(f"{VIEW} -t application/zip -d {address('Loaded.penpot.zip')}").strip())
time.sleep(12)
shot("15-loaded")
check("starts with a download from Penpot", shows("Loaded"))

say(shell(f"am start -W -a android.intent.action.SEND {GRANT} -t application/octet-stream "
          f"--eu android.intent.extra.STREAM {address('Shared.penpot')} -d {address('Shared.penpot')} {APP}").strip())
time.sleep(8)
shot("16-shared")
check("opens what another app shares", shows("Shared"))
check("there is still only one of it", windows() == 1)

say(shell(f"{VIEW} -t application/zip -d {address('Photos.zip')}").strip())
time.sleep(1)
shot("17-other")
check("says that a ZIP is something else", shows("Not a .penpot"))

# Back from the list of recent apps, nothing opens by itself.
shell("input keyevent KEYCODE_HOME")
time.sleep(2)
start()
shot("18-back")
check("comes back as it was", windows() == 1)
check("still runs", bool(shell(f"pidof {APP}").strip()))
sys.exit(finish())
