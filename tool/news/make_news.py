#!/usr/bin/env python3
"""Films the pictures of the window “What's new”, see `lib/ui/news.dart`.

    python3 tool/news/make_news.py 0.51.0 [scene …] [--sheet sheet.png]

The scenes of a version are in `<version>.js` beside this file, what they share
is in `stage.js`. Every scene becomes an animated WebP in `assets/news/` that
runs in a loop, and a still beside it for people who have turned animations off.
With --sheet only a sheet with some moments of every scene is made, to look at.

Needs Playwright with Chrome, ffmpeg with libwebp and the fonts that the scenes
name. The old pictures can go as soon as `lib/ui/news.dart` does not name them
anymore, they only make the app larger."""
import io
import pathlib
import subprocess
import sys
import tempfile

from PIL import Image
from playwright.sync_api import sync_playwright

HERE = pathlib.Path(__file__).parent
ROOT = HERE.parent.parent
RATE = 25

arguments = sys.argv[1:]
sheet = None
if "--sheet" in arguments:
    i = arguments.index("--sheet")
    sheet = arguments[i + 1]
    del arguments[i:i + 2]
version, *wanted = arguments
target = ROOT / "assets/news"
target.mkdir(exist_ok=True)

page_html = f"""<!doctype html><meta charset="utf-8"><style>
@font-face {{ font-family: Work; font-weight: 600; src: url("file://{ROOT}/assets/fonts/WorkSans-600.ttf") }}
body {{ margin: 0 }} svg {{ display: block }}</style><div id="stage"></div>
<script>{(HERE / "stage.js").read_text()}</script><script>{(HERE / f"{version}.js").read_text()}</script>"""

with sync_playwright() as playwright, tempfile.TemporaryDirectory() as folder:
    html = pathlib.Path(folder) / "news.html"
    html.write_text(page_html)
    browser = playwright.chromium.launch(channel="chrome", args=["--allow-file-access-from-files"])
    page = browser.new_page(viewport={"width": 324, "height": 496}, device_scale_factor=2)
    page.goto(f"file://{html}")

    def shoot(name, second):
        page.evaluate("([name, t]) => show(name, t)", [name, second])
        return page.screenshot(type="png")

    names = [entry for entry in page.evaluate("sceneNames()") if not wanted or entry[0] in wanted]
    for name, _, _ in names:
        # Every font is asked for once, so that none is missing in the first frame.
        shoot(name, 0)
    page.evaluate("document.fonts.ready")
    if sheet:
        steps = 8
        whole = Image.new("RGB", (steps * 200, len(names) * 306))
        for row, (name, seconds, _) in enumerate(names):
            for column in range(steps):
                frame = Image.open(io.BytesIO(shoot(name, seconds * column / steps)))
                whole.paste(frame.convert("RGB").resize((200, 306)), (column * 200, row * 306))
        whole.save(sheet)
        names = []
    for name, seconds, still in names:
        frames = round(seconds * RATE)
        ffmpeg = subprocess.Popen(
            ["ffmpeg", "-y", "-loglevel", "error", "-f", "image2pipe", "-framerate", str(RATE), "-c:v", "png",
             "-i", "-", "-c:v", "libwebp_anim", "-lossless", "0", "-q:v", "70", "-compression_level", "6",
             "-loop", "0", str(target / f"{version}-{name}.webp")], stdin=subprocess.PIPE)
        for frame in range(frames):
            ffmpeg.stdin.write(shoot(name, frame / RATE))
        ffmpeg.stdin.close()
        assert ffmpeg.wait() == 0
        Image.open(io.BytesIO(shoot(name, still))).convert("RGB").save(
            target / f"{version}-{name}-still.webp", quality=85, method=6)
        for suffix in ("", "-still"):
            file = target / f"{version}-{name}{suffix}.webp"
            print(file.name, file.stat().st_size // 1024, "KB")
    browser.close()
