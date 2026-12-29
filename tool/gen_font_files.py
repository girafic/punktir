"""Writes assets/gfont-files.txt: where the files of all Google Fonts are.

    python3 tool/gen_font_files.py <penpot>/common/resources/fonts/gfonts.*.json

One line per family: name; folder with the version; its styles in CSS notation
with the name of their file. A Penpot server hands them out under
`internal/gfonts/font/`.
"""

import json
import sys

START = "https://fonts.gstatic.com/s/"


def style(variant):
    weight = variant.removesuffix("italic").replace("regular", "") or "400"
    return weight + ("i" if variant.endswith("italic") else "")


lines = []
for font in json.load(open(sys.argv[1]))["items"]:
    folder = None
    files = []
    for variant, url in font["files"].items():
        assert url.startswith(START), url
        place, name = url[len(START):].rsplit("/", 1)
        assert folder in (None, place), url
        folder = place
        files.append(f"{style(variant)}={name.removesuffix('.ttf')}")
    lines.append(f"{font['family']};{folder};{','.join(files)}\n")
open("assets/gfont-files.txt", "w").write("".join(lines))
