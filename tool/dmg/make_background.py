"""Draws the background of the disk image for macOS, in the normal size and for
Retina displays.

    pip install cairosvg
    python3 tool/dmg/make_background.py

The places of the icons are in settings.py. There is no text on it, so it fits
every language.
"""

from pathlib import Path

import cairosvg

HERE = Path(__file__).parent
# A little higher than what the window shows, its title bar differs between the
# versions of macOS.
WIDTH, HEIGHT = 640, 420
INK, POINTER = "#22222A", "#EB4A35"

# The frame around “Applications”, like the one in the icon. Its lower right
# corner is open for the pointer.
LEFT, TOP, RIGHT, BOTTOM, CORNER = 366, 98, 554, 286, 26


def dashes(start: float, end: float, count: int, length: float) -> list[float]:
    """Where [count] dashes begin, spread evenly from [start] to [end]."""
    gap = (end - start - count * length) / (count + 1)
    return [start + gap + i * (length + gap) for i in range(count)]


lines = [
    f"M{LEFT} {TOP + 44}V{TOP + CORNER}A{CORNER} {CORNER} 0 0 1 {LEFT + CORNER} {TOP}H{LEFT + 44}",
    f"M{RIGHT - 44} {TOP}H{RIGHT - CORNER}A{CORNER} {CORNER} 0 0 1 {RIGHT} {TOP + CORNER}V{TOP + 44}",
    f"M{LEFT} {BOTTOM - 44}V{BOTTOM - CORNER}A{CORNER} {CORNER} 0 0 0 {LEFT + CORNER} {BOTTOM}H{LEFT + 44}",
]
for x in dashes(LEFT + 44, RIGHT - 44, 2, 22):
    lines.append(f"M{x:.1f} {TOP}h22")
for y in dashes(TOP + 44, BOTTOM - 44, 2, 22):
    lines.append(f"M{LEFT} {y:.1f}v22M{RIGHT} {y:.1f}v22")
for x in dashes(LEFT + 44, RIGHT - 44, 2, 22):
    lines.append(f"M{x:.1f} {BOTTOM}h22")

# From the app to the frame.
way = "".join(f"M{x} 190h.01" for x in range(250, 340, 17))

SVG = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {HEIGHT}">
  <defs>
    <linearGradient id="surface" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#F6EFE0"/>
      <stop offset="1" stop-color="#E2D4B8"/>
    </linearGradient>
    <pattern id="grid" width="20" height="20" patternUnits="userSpaceOnUse">
      <circle cx="10" cy="10" r="0.9" fill="{INK}" fill-opacity="0.13"/>
    </pattern>
  </defs>
  <rect width="{WIDTH}" height="{HEIGHT}" fill="url(#surface)"/>
  <rect width="{WIDTH}" height="{HEIGHT}" fill="url(#grid)"/>
  <g fill="none" stroke="{INK}" stroke-linecap="round" stroke-linejoin="round">
    <path d="{''.join(lines)}" stroke-width="7"/>
    <path d="{way}" stroke-width="7"/>
  </g>
  <g transform="translate({RIGHT - 26} {BOTTOM - 26}) scale(0.2)">
    <path d="M0 0L310 118L178 178L118 310Z" fill="{POINTER}" stroke="{POINTER}" stroke-width="64" stroke-linejoin="round"/>
  </g>
</svg>
"""

for name, scale in (("background.png", 1), ("background@2x.png", 2)):
    cairosvg.svg2png(
        SVG.encode(),
        write_to=str(HERE / name),
        output_width=WIDTH * scale,
        output_height=HEIGHT * scale,
    )
