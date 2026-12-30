"""Draws the app icon from icon.svg in all sizes of the platforms.

    pip install cairosvg pillow
    python3 tool/icon/make_icons.py
"""

import io
import json
import re
from pathlib import Path

import cairosvg
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SVG = (Path(__file__).parent / "icon.svg").read_text()
DEFS = re.search(r"<defs>.*?</defs>", SVG, re.S).group(0)
EDGE = re.search(r'<rect id="edge".*?/>', SVG, re.S).group(0)
SIGN = re.search(r'<g id="sign".*?</g>', SVG, re.S).group(0)
GRADIENT = re.findall(r'stop-color="(#\w+)"', DEFS)


def drawing(body: str) -> str:
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">'
        f"{DEFS}{body}</svg>"
    )


def scaled(body: str, factor: float) -> str:
    shift = 512 * (1 - factor)
    return f'<g transform="translate({shift} {shift}) scale({factor})">{body}</g>'


ROUNDED = SVG
# iOS rounds the corners itself and allows no transparency.
SQUARE = drawing(f'<rect width="1024" height="1024" fill="url(#surface)"/>{SIGN}')
# On the Mac there has to be a margin around the area, 824 of 1024.
MAC = drawing(
    scaled(
        '<rect width="1024" height="1024" rx="230" fill="url(#surface)"/>'
        f"{EDGE}{SIGN}",
        824 / 1024,
    )
)
# Of 108 dp, Android only shows the inner 66 for certain.
FOREGROUND = drawing(scaled(SIGN, 0.6))


def render(svg: str, size: int) -> Image.Image:
    # Scaled down from twice the size, small versions stay clean.
    data = cairosvg.svg2png(svg.encode(), output_width=size * 2, output_height=size * 2)
    image = Image.open(io.BytesIO(data)).convert("RGBA")
    return image.resize((size, size), Image.LANCZOS)


def save(svg: str, size: int, path: str, *, opaque: bool = False) -> None:
    target = ROOT / path
    target.parent.mkdir(parents=True, exist_ok=True)
    image = render(svg, size)
    (image.convert("RGB") if opaque else image).save(target)


def main() -> None:
    mac = "macos/Runner/Assets.xcassets/AppIcon.appiconset"
    for size in (16, 32, 64, 128, 256, 512, 1024):
        save(MAC, size, f"{mac}/app_icon_{size}.png")

    ios = "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    for entry in json.loads((ROOT / ios / "Contents.json").read_text())["images"]:
        points = float(entry["size"].split("x")[0])
        size = round(points * int(entry["scale"][0]))
        save(SQUARE, size, f"{ios}/{entry['filename']}", opaque=True)

    res = "android/app/src/main/res"
    for name, scale in (
        ("mdpi", 1),
        ("hdpi", 1.5),
        ("xhdpi", 2),
        ("xxhdpi", 3),
        ("xxxhdpi", 4),
    ):
        save(ROUNDED, round(48 * scale), f"{res}/mipmap-{name}/ic_launcher.png")
        save(
            FOREGROUND,
            round(108 * scale),
            f"{res}/mipmap-{name}/ic_launcher_foreground.png",
        )
    (ROOT / res / "drawable/ic_launcher_background.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">\n'
        f'    <gradient android:angle="315" android:startColor="{GRADIENT[0]}" android:endColor="{GRADIENT[1]}"/>\n'
        "</shape>\n"
    )
    adaptive = ROOT / res / "mipmap-anydpi-v26/ic_launcher.xml"
    adaptive.parent.mkdir(exist_ok=True)
    adaptive.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@drawable/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        '    <monochrome android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        "</adaptive-icon>\n"
    )

    sizes = (16, 24, 32, 48, 64, 128, 256)
    images = [render(ROUNDED, size) for size in sizes]
    images[-1].save(
        ROOT / "windows/runner/resources/app_icon.ico",
        sizes=[(size, size) for size in sizes],
        append_images=images[:-1],
    )

    save(ROUNDED, 256, "linux/runner/resources/app_icon.png")
    for size in (16, 24, 32, 48, 64, 128, 256, 512):
        save(ROUNDED, size, f"linux/packaging/icons/{size}.png")

    installer()


def installer() -> None:
    """The two pictures of the installer for Windows, for screens of 100, 150 and
    200 %: beside the last page, and in the corner of the others."""
    folder = ROOT / "windows/installer"
    for scale in (1, 1.5, 2):
        width, height = round(164 * scale), round(314 * scale)
        size = round(96 * scale)
        image = Image.new("RGB", (width, height), "#18181A")
        logo = render(ROUNDED, size)
        image.paste(logo, ((width - size) // 2, (height - size) // 2), logo)
        image.save(folder / f"side-{round(100 * scale)}.bmp")
        size = round(55 * scale)
        image = Image.new("RGB", (size, size), "white")
        inner = round(40 * scale)
        logo = render(ROUNDED, inner)
        image.paste(logo, ((size - inner) // 2, (size - inner) // 2), logo)
        image.save(folder / f"corner-{round(100 * scale)}.bmp")


if __name__ == "__main__":
    main()
