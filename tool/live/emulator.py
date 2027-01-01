"""What android.py and android_update.py need to operate the emulator."""

import os
import re
import subprocess
import time
import xml.etree.ElementTree as ET

APP = "de.girafic.punktir"
FOLDER = "/sdcard/Download"
OUT = "build/live"
failures = []


def adb(*args, binary=False):
    result = subprocess.run(["adb", *args], capture_output=True, timeout=90)
    return result.stdout if binary else result.stdout.decode(errors="replace")


def shell(command):
    return adb("shell", command)


def say(text):
    print(text, flush=True)
    with open(f"{OUT}/start.txt", "a", encoding="utf8") as file:
        file.write(text + "\n")


def shot(name):
    with open(f"{OUT}/{name}.png", "wb") as file:
        file.write(adb("exec-out", "screencap", "-p", binary=True))


def nodes():
    """What is on the screen, in the app and in the dialogs of the system."""
    for _ in range(4):
        shell("uiautomator dump /sdcard/ui.xml")
        text = shell("cat /sdcard/ui.xml")
        try:
            tree = ET.fromstring(text[text.index("<?xml") :].strip())
        except (ValueError, ET.ParseError):
            time.sleep(2)
            continue
        found = []
        for node in tree.iter("node"):
            label = node.get("text") or node.get("content-desc") or ""
            if not label and node.get("class") == "android.widget.EditText":
                label = "(empty field)"
            box = [int(n) for n in re.findall(r"\d+", node.get("bounds", ""))]
            if label and len(box) == 4:
                found.append((label, box))
        if any("isn't responding" in label for label, _ in found):
            x0, y0, x1, y1 = next(box for label, box in found if label == "Wait")
            shell(f"input tap {(x0 + x1) // 2} {(y0 + y1) // 2}")
            time.sleep(5)
            continue
        return found
    return []


def tap(*labels, wait=2, tries=4):
    """Taps the first thing that has one of these [labels]."""
    seen = []
    for _ in range(tries):
        seen = nodes()
        for exact in (True, False):
            for label in labels:
                for text, (x0, y0, x1, y1) in seen:
                    # Shortcuts are in a line of their own.
                    text = text.strip().lower().split("\n")[0]
                    wanted = label.lower()
                    if text == wanted or (not exact and wanted in text):
                        shell(f"input tap {(x0 + x1) // 2} {(y0 + y1) // 2}")
                        time.sleep(wait)
                        return True
        time.sleep(2)
    say(f"not found: {' / '.join(labels)}, there is: {[text[:40] for text, _ in seen][:60]}")
    return False


def check(name, is_right):
    say(f"{'ok' if is_right else 'FAILED'}: {name}")
    if not is_right:
        failures.append(name)


def size(name):
    """Of a file in the downloads, 0 if there is none."""
    text = shell(f"stat -c %s '{FOLDER}/{name}' 2>/dev/null").strip()
    return int(text) if text.isdigit() else 0


def checksum(name):
    return shell(f"cksum '{FOLDER}/{name}' 2>/dev/null").split(" ")[0]


def start():
    shell(f"am start -W -n {APP}/.MainActivity")
    time.sleep(10)


def choose(name):
    """Picks a file from the downloads in the dialog of the system."""
    if any(name in text for text, _ in nodes()):
        return tap(name, wait=8)
    tap("Show roots")
    tap("Downloads")
    return tap(name, wait=8)


def menu(entry, wait=5):
    return tap("Main menu") and tap("File") and tap(entry, wait=wait)


def install(path):
    """And waits until the system is ready for it."""
    os.makedirs(OUT, exist_ok=True)
    say(shell("getprop ro.build.version.release").strip() + " " + shell("wm size").strip())
    print(adb("install", "-r", path))
    adb("logcat", "-c")
    # The emulator is slow at first, and other apps would complain in front of ours.
    shell("settings put global hide_error_dialogs 1")
    time.sleep(30)
    # The storage takes its time after the start too.
    for _ in range(20):
        adb("push", "assets/demo.penpot", f"{FOLDER}/Work.penpot")
        if size("Work.penpot"):
            break
        time.sleep(5)
    shell("content call --uri content://media --method scan_volume --arg external_primary")
    say(shell(f"ls -l {FOLDER}").strip())


def finish():
    """What the system has written down, and how it went."""
    with open(f"{OUT}/logcat.txt", "w", encoding="utf8") as file:
        file.write(shell("logcat -d -v brief '*:W' | grep -i 'flutter\\|punktir\\|AndroidRuntime\\|DEBUG' | tail -300"))
    return 1 if failures else 0
