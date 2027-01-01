#!/usr/bin/env python3
"""Runs a plugin with a window on an Android emulator, for
.github/workflows/live.yml: installs it from a server on this machine, touches
its page, types, lets it ask, save and choose something, and moves its window.
"""

import re
import subprocess
import sys
import time

from emulator import APP, FOLDER, OUT, adb, check, choose, finish, install, nodes, say, shell, shot, start, tap

server = subprocess.Popen(
    [sys.executable, "-m", "http.server", "8124", "--bind", "127.0.0.1", "--directory", "tool/live/plugin"],
    stdout=open(f"{OUT}/server.txt", "w"), stderr=subprocess.STDOUT,
)


def labels():
    return [label.strip() for label, _ in nodes()]


def box_of(label):
    """The last one with that name, it is in front."""
    found = [box for text, box in nodes() if text.strip().split("\n")[0] == label]
    return found[-1] if found else None


def wait_for(word, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        if any(word in label for label in labels()):
            return True
        time.sleep(2)
    say(f"never came: {word}, there is: {[label[:40] for label in labels()][:70]}")
    return False


def swipe(x0, y0, x1, y1, milliseconds=600):
    shell(f"input swipe {x0} {y0} {x1} {y1} {milliseconds}")
    time.sleep(3)


def has_keyboard():
    return "mInputShown=true" in shell("dumpsys input_method | grep mInputShown")


install(sys.argv[1])
# For the page, this machine is the device itself. Otherwise it would not be a
# safe place for the clipboard, as without encryption on the web.
adb("reverse", "tcp:8124", "tcp:8124")
# The emulator has keys, but a tablet has not.
shell("settings put secure show_ime_with_hard_keyboard 1")
start()
width, height = (
    int(n) for n in re.findall(r"(\d+)x(\d+)", shell("dumpsys window displays | grep -m1 cur="))[0]
)
tap("Open file", wait=4)
choose("Work.penpot")

# --- Installing ---------------------------------------------------------------

tap("Main menu")
shot("1-menu")
check("the menu offers plugins", tap("Plugins"))
tap("Plugins manager", wait=3)
tap("Write a plugin URL")
shell("input text http://127.0.0.1:8124/manifest.json")
time.sleep(2)
shot("2-address")
tap("Install", wait=4)
shot("3-question")
check("it asks what the plugin may do", any("wants access to" in label.lower() for label in labels()))
tap("Allow", wait=4)
shot("4-installed")
tap("Open", wait=10)
shot("5-open")

# --- The page -----------------------------------------------------------------

check("the page and the code talk to each other", wait_for("Answer äöü"))
check("too much recursion only ends the call", any("Answer äöü" in l and "Error" in l for l in labels()))

field = box_of("(empty field)")
say(f"field: {field}")
if field:
    shell(f"input tap {(field[0] + field[2]) // 2} {(field[1] + field[3]) // 2}")
    time.sleep(4)
    shot("6-keyboard")
    check("the keyboard comes", has_keyboard())
    above = box_of("(empty field)")
    say(f"above the keyboard: {above}, window: {box_of('Test plugin')}")
    shell("input text rte")
    shell("input keyevent KEYCODE_ENTER")
    check("what someone types gets there", wait_for("Typed rte"))
    # On the canvas, above the keyboard.
    shell(f"input tap {width * 2 // 5} {height // 3}")
    time.sleep(3)
    shot("7-beside")
    check("a tap beside it closes the keyboard", not has_keyboard())
    shell("input keyevent KEYCODE_R")
    time.sleep(1)
    swipe(width // 3, height * 3 // 4, width // 3 + 160, height * 3 // 4 + 60)
    check("and shortcuts belong to the app again", any(label == "Rectangle" for label in labels()))

tap("Ask", wait=3)
shot("8-prompt")
check("the page can ask", wait_for("What is it called?", 5))
tap("OK", wait=3)
shot("9-confirm")
tap("OK", wait=3)
check("and gets the answer", wait_for("Asked Nobody"))

tap("Save text", wait=6)
shot("10-save")
tap("Save", wait=6)
say(shell(f"ls -l {FOLDER}").strip())
check("the page can save a file", shell(f"cat {FOLDER}/greeting.txt").strip() == "Grüße")

adb("push", f"{OUT}/5-open.png", f"{FOLDER}/Picture.png")
shell("content call --uri content://media --method scan_volume --arg external_primary")
time.sleep(3)
tap("Choose image", wait=6)
shot("11-choose")
# Android offers the photos, or the files.
if not tap("Photo taken", wait=4, tries=1):
    choose("Picture.png")
shot("12-chosen")
check("the page can read a file", wait_for("Chosen image"))

kind = next((box for label, box in nodes() if "Round" in label or label == "Kind"), None)
if kind:
    # What opens there is not in the description of the screen.
    x, y = (kind[0] + kind[2]) // 2, (kind[1] + kind[3]) // 2
    shell(f"input tap {x} {y}")
    time.sleep(3)
    shot("12-select")
    shell(f"input tap {x} {y + 189}")
    time.sleep(3)
check("the page can offer a choice", wait_for("Kind Square", 6))

tap("Copy text", wait=3)
check("the page can copy", wait_for("Copied From the page", 6))

top = box_of("Line 2")
if top:
    x = (top[0] + top[2]) // 2
    swipe(x, top[1] + 160, x, top[1] - 60)
    check("the page scrolls", wait_for("Scrolled true"))
shot("13-scrolled")

# --- The window ---------------------------------------------------------------

title = box_of("Test plugin")
say(f"title: {title}")
if title:
    x, y = title[0] + 60, (title[1] + title[3]) // 2
    swipe(x, y, x - 500, y + 120)
    moved = box_of("Test plugin")
    say(f"moved: {moved}")
    check("the window moves", bool(moved) and moved[0] < title[0] - 300)
shot("14-moved")

tap("Main menu", wait=2)
shot("15-menu-above")
shell("input keyevent KEYCODE_ESCAPE")
time.sleep(2)

tap("Somewhere else", wait=8)
shot("16-browser")
front = shell("dumpsys activity activities | grep -m1 ResumedActivity")
say(front.strip())
check("links open in the browser", APP not in front)
start()
shot("17-back")
check("the page is still there", box_of("Test plugin") is not None)

close = [box for label, box in nodes() if label.strip() == "Close"]
if close:
    x0, y0, x1, y1 = close[-1]
    shell(f"input tap {(x0 + x1) // 2} {(y0 + y1) // 2}")
    time.sleep(3)
shot("18-closed")
check("it closes", box_of("Somewhere else") is None)
check("still runs", bool(shell(f"pidof {APP}").strip()))
with open(f"{OUT}/page.txt", "w", encoding="utf8") as file:
    file.write(shell("logcat -d | grep -i 'chromium\\|PAGE\\|flutter' | tail -200"))
server.terminate()
sys.exit(finish())
