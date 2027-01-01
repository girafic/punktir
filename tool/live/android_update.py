#!/usr/bin/env python3
"""Lets the app update itself on an Android emulator, for .github/workflows/live.yml.

`tool/live/updates.sh android` has built both versions. The first one loads the
next one from this machine, and then the system asks about it: once someone says
no, once the file is damaged, and then it installs.
"""

import datetime
import json
import re
import subprocess
import sys
import time

from emulator import APP, OUT, adb, check, choose, finish, install, nodes, say, shell, shot, start, tap

WORK = "build/updates"
DATA = f"/data/data/{APP}"


def version():
    found = re.search(r"versionName=(\S+)", shell(f"dumpsys package {APP}"))
    return found[1] if found else ""


def labels():
    return [label.strip() for label, _ in nodes()]


def wait_for(*words, seconds=60):
    """Until one of them stands on the screen."""
    end = time.time() + seconds
    while time.time() < end:
        if any(word in label for label in labels() for word in words):
            return True
        time.sleep(3)
    say(f"never came: {words}, there is: {[label[:50] for label in labels()][:40]}")
    return False


def leave_settings():
    for _ in range(4):
        if "Allow from this source" not in labels():
            break
        tap("Navigate up", wait=4, tries=1)


def confirm(name):
    """Allows the app to install something, if the system asks for that, and
    waits for its question about the new version."""
    shot(f"{name}-asked")
    if any("allowed to install" in label or "unknown apps" in label for label in labels()):
        tap("Settings", wait=5)
        shot(f"{name}-settings")
        tap("Allow from this source", wait=3)
        # Newer versions go on by themselves, older ones after going back.
        if not wait_for("update this app", seconds=8):
            leave_settings()
        shot(f"{name}-allowed")
    return wait_for("update this app", "Update", seconds=20)


def dialog():
    """The entry in the menu says it already."""
    tap("Main menu")
    tap("Help & info")
    tap("99.0.0 is available", wait=3)


server = subprocess.Popen(
    [sys.executable, "-m", "http.server", "8123", "--bind", "127.0.0.1", "--directory", f"{WORK}/site"],
    stdout=open(f"{OUT}/server.txt", "w"), stderr=subprocess.STDOUT,
)
install(f"{WORK}/first.apk")
before = version()
say(f"There is {before}.")
start()
# Write down what someone sets who wants everything to happen by itself.
print(adb("root"))
time.sleep(5)
shell(f"am force-stop {APP}")
path = shell(f"find {DATA} -name settings.json").strip().split("\n")[0]
settings = json.loads(shell(f"cat {path}"))
settings.update(
    installsUpdates=True, latestVersion="99.0.0", seenVersion=before, language="en",
    lookedForUpdates=datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z"),
)
with open("build/settings.json", "w") as file:
    json.dump(settings, file)
owner = shell(f"stat -c %U {DATA}").strip()
adb("push", "build/settings.json", path)
shell(f"chown {owner}:{owner} {path} && restorecon {path}")

start()
check("it loads the new version by itself", wait_for("99.0.0 is ready"))
shot("1-ready")
file = shell(f"find {DATA}/cache/updates -name '*.apk'").strip()
say(shell(f"ls -l {DATA}/cache/updates").strip())

# Something open that is not saved.
tap("Open file", wait=4)
choose("Work.penpot")
width, height = (
    int(n) for n in re.findall(r"(\d+)x(\d+)", shell("dumpsys window displays | grep -m1 cur="))[0]
)
shell("input keyevent 46")
time.sleep(1)
shell(f"input swipe {width // 2} {height * 3 // 4} {width // 2 + 160} {height * 3 // 4 + 110} 700")
time.sleep(3)
shot("2-changed")
dialog()
shot("3-dialog")
tap("Install now", wait=6)
check("the system asks", confirm("4"))
shot("5-question")
tap("Cancel", wait=4)
leave_settings()
shot("6-no")
check("whoever says no goes on working", version() == before and bool(shell(f"pidof {APP}").strip()))

# It was fine when it came, and now it is not.
shell(f"cp {file} /data/local/tmp/good.apk; printf x | dd of={file} bs=1 seek=100000 conv=notrunc")
say(f"in front: {[label[:40] for label in labels()][:30]}")
if not any("Install now" in label for label in labels()):
    dialog()
tap("Install now", wait=4)
shot("7-damaged")
check("a damaged one goes no further", wait_for("The signature is not right.", seconds=10))
check("and is gone", not shell(f"ls {DATA}/cache/updates | grep apk").strip())
# What lies around the dialog and its cross have the same name as the button.
x0, y0, x1, y1 = [box for label, box in nodes() if label.strip() == "Close"][-1]
shell(f"input tap {(x0 + x1) // 2} {(y0 + y1) // 2}")
time.sleep(3)

# Again, this time by hand.
dialog()
shot("8-again")
tap("Install", wait=3)
check("it loads it again", wait_for("99.0.0 is ready"))
tap("Install now", wait=6)
confirm("9")
tap("Update", wait=5)
for _ in range(30):
    if version() == "99.0.0":
        break
    time.sleep(2)
shot("10-installed")
check("the new version is there", version() == "99.0.0")
if not tap("Open", wait=12, tries=8):
    start()
shot("11-new")
check("it opens", bool(shell(f"pidof {APP}").strip()))
check("with what was open", any("Work" in label or "Demo" in label for label in labels()))
say(f"There is: {[label[:40] for label in labels()][:30]}")
say(shell(f"ls -l {DATA}/cache/updates 2>&1").strip())
server.terminate()
sys.exit(finish())
