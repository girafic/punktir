#!/usr/bin/env python3
"""Creates a very large .penpot file to see how fast the editor is: hundreds of
different boards that form the icon of the app from far away.

    python3 tool/make_stress.py big.penpot [columns] [rows]

Without columns and rows it is 44 x 28 fields. A field holds one wide board or
two narrow ones."""
import json
import math
import random
import sys
import zipfile

from make_demo import ROOT, Page, fill, gradient, shadow, stroke, uid

PITCH, SIZE = 880, 800
FILE, PAGE = uid("stress"), uid("stress-page")


class Look:
    """Colors that look like one from far away."""

    def __init__(self, name, ground, card, text, muted, line, accents, shades):
        self.name, self.ground, self.card, self.text = name, ground, card, text
        self.muted, self.line, self.accents, self.shades = muted, line, accents, shades


PAPER = Look("Paper", ["#FBF6EC", "#F8F1E2", "#F5EDDC"], "#FFFFFF", "#22222A", "#8F8877", "#E7DCC5",
             ["#EB4A35", "#4F9A63", "#E0A93B", "#4B6BD6", "#8C5BD6", "#2BA6A0"], ["#EFE5D0", "#E9DCC2", "#F3EADA"])
INK = Look("Ink", ["#22222A", "#1D1D24", "#26262F"], "#30303B", "#F6EFE0", "#8E8D9C", "#3B3B48",
           ["#EB4A35", "#7FD1A0", "#F2C35B", "#8AA2FF", "#C69CFF", "#6FD9D2"], ["#34343F", "#2B2B35", "#3A3A47"])
RED = Look("Pointer", ["#EB4A35", "#E64530", "#EF5340"], "#F4705D", "#FFF6EA", "#FFCBC1", "#F98574",
           ["#22222A", "#FFD98A", "#FFF6EA", "#7A1F14", "#FFB199", "#5B150D"], ["#F2624E", "#DB3B27", "#F67C6A"])

PEOPLE = ["Mara", "Jonas", "Aylin", "Theo", "Nadja", "Emil", "Lina", "Oskar", "Yuki", "Paulo", "Ines", "Karim", "Freya", "Ivo"]
THINGS = ["Lamp", "Chair", "Vase", "Kettle", "Basket", "Mirror", "Clock", "Blanket", "Stool", "Teapot", "Shelf", "Rug"]
TASKS = ["Check the copy", "New icons", "Fix the header", "Talk to print", "Test on tablet", "Clean up tokens",
         "Order paper", "Write release notes", "Second draft", "Measure again"]
SONGS = ["Night train", "Slow river", "Paper moons", "Second floor", "Salt and wind", "Low tide", "North window"]
LINES = ["See you at ten?", "I moved the boards.", "Looks good to me", "Can you share the file?", "On my way",
         "Which version?", "The last one, I think", "Perfect, thanks!", "Lunch first", "Done."]


def corners(r):
    return dict(r1=r, r2=r, r3=r, r4=r)


def arc(cx, cy, r, start, end):
    """Part of a circle as a path, angles in degrees from the top."""
    count = max(1, math.ceil(abs(end - start) / 90))
    step = math.radians((end - start) / count)
    k = 4 / 3 * math.tan(step / 4) * r
    out, a = [], math.radians(start - 90)
    out.append(f"M{cx + r * math.cos(a):.2f},{cy + r * math.sin(a):.2f}")
    for _ in range(count):
        b = a + step
        out.append(f"C{cx + r * math.cos(a) - k * math.sin(a):.2f},{cy + r * math.sin(a) + k * math.cos(a):.2f},"
                   f"{cx + r * math.cos(b) + k * math.sin(b):.2f},{cy + r * math.sin(b) - k * math.cos(b):.2f},"
                   f"{cx + r * math.cos(b):.2f},{cy + r * math.sin(b):.2f}")
        a = b
    return "".join(out)


class Board:
    def __init__(self, page, look, rnd, name, x, y, w, h):
        self.page, self.look, self.rnd, self.x, self.y, self.w, self.h = page, look, rnd, x, y, w, h
        self.key, self.n = f"stress{x},{y}", 0
        self.id = page.add(uid(self.key), "frame", name, x, y, w, h, shapes=[], showContent=False,
                           fills=[fill(rnd.choice(look.ground))], **corners(28))

    def _id(self):
        self.n += 1
        return uid(f"{self.key}/{self.n}")

    def rect(self, x, y, w, h, color, r=0, name="Rectangle", parent=None, **kw):
        fills = color if isinstance(color, list) else [fill(color)]
        return self.page.add(self._id(), "rect", name, self.x + x, self.y + y, w, h, parent or self.id, fills=fills, **corners(r), **kw)

    def dot(self, cx, cy, r, color, name="Ellipse", parent=None, **kw):
        fills = color if isinstance(color, list) else [fill(color)]
        return self.page.add(self._id(), "circle", name, self.x + cx - r, self.y + cy - r, 2 * r, 2 * r, parent or self.id, fills=fills, **kw)

    def group(self, name, x, y, w, h):
        return self.page.add(self._id(), "group", name, self.x + x, self.y + y, w, h, self.id, shapes=[])

    def text(self, x, y, w, text, size=16, weight=400, color=None, align="left", parent=None):
        self.n += 1
        sid = self.page.text(f"{self.key}/{self.n}", self.x + x, self.y + y, w, round(size * 1.35), text,
                             parent or self.id, size, weight, color or self.look.text, align)
        self.page.objects[sid]["name"] = text
        return sid

    def path(self, points, box, name="Path", parent=None, **kw):
        """`points` is the text of a path that already counts from the page."""
        x, y, w, h = box
        return self.page.add(self._id(), "path", name, self.x + x, self.y + y, w, h, parent or self.id, content=points, **kw)

    def ring(self, cx, cy, r, start, end, color, width, parent=None):
        self.path(arc(self.x + cx, self.y + cy, r, start, end), (cx - r, cy - r, 2 * r, 2 * r), "Arc", parent,
                  strokes=[stroke(color, width, strokeCapStart="round", strokeCapEnd="round")])

    def curve(self, x, y, w, h, values, color, width=4, area=None):
        step = w / (len(values) - 1)
        at = [(self.x + x + i * step, self.y + y + h * (1 - v)) for i, v in enumerate(values)]
        line = f"M{at[0][0]:.2f},{at[0][1]:.2f}" + "".join(
            f"C{a[0] + step / 2:.2f},{a[1]:.2f},{b[0] - step / 2:.2f},{b[1]:.2f},{b[0]:.2f},{b[1]:.2f}" for a, b in zip(at, at[1:]))
        if area:
            self.path(line + f"L{self.x + x + w:.2f},{self.y + y + h:.2f}L{self.x + x:.2f},{self.y + y + h:.2f}Z", (x, y, w, h), "Area",
                      fills=[gradient("linear", [(area, .45, 0), (area, 0, 1)])])
        self.path(line, (x, y, w, h), "Line", strokes=[stroke(color, width, strokeCapStart="round", strokeCapEnd="round")])

    def accent(self):
        return self.rnd.choice(self.look.accents)

    def values(self, count, low=.15, high=1):
        return [self.rnd.uniform(low, high) for _ in range(count)]


# --- Wide boards -------------------------------------------------------------

def dashboard(b):
    k, r = b.look, b.rnd
    b.rect(0, 0, 176, 800, k.card, name="Sidebar")
    b.dot(44, 48, 16, b.accent(), "Logo")
    b.text(70, 37, 100, "Orbit", 18, 700)
    for i, name in enumerate(("Overview", "Orders", "Customers", "Stock", "Reports", "Settings")):
        if i == 0:
            b.rect(16, 104, 144, 40, k.line, 12, "Active")
        b.rect(30, 117 + i * 48, 14, 14, k.accents[0] if i == 0 else k.muted, 4, "Icon")
        b.text(56, 113 + i * 48, 110, name, 14, 600 if i == 0 else 400, k.text if i == 0 else k.muted)
    b.text(208, 34, 300, "Good morning, " + r.choice(PEOPLE), 26, 700)
    b.text(208, 70, 300, f"Week {r.randint(1, 52)}", 14, 400, k.muted)
    for i, name in enumerate(("Revenue", "Orders", "Returns")):
        x = 208 + i * 192
        b.rect(x, 108, 176, 104, k.card, 18, "Card", shadow=[shadow("#000000", 0, 4, 14, opacity=.08)])
        b.text(x + 18, 124, 140, name, 13, 500, k.muted)
        b.text(x + 18, 146, 140, f"{r.randint(2, 98)},{r.randint(100, 999)}", 24, 700)
        b.rect(x + 18, 184, 52, 14, b.accent(), 7, "Trend")
    b.rect(208, 232, 368, 268, k.card, 18, "Chart")
    b.text(228, 248, 200, "Per month", 15, 600)
    for i, v in enumerate(b.values(12)):
        b.rect(230 + i * 28, 462 - 160 * v, 18, 160 * v, k.accents[0] if i == 8 else k.line, 6, "Bar")
        b.text(224 + i * 28, 470, 30, "JFMAMJJASOND"[i], 11, 400, k.muted, "center")
    b.rect(592, 232, 168, 268, k.card, 18, "Share")
    start = 0
    for i, part in enumerate((.42, .27, .19)):
        b.ring(676, 330, 48, start * 360 + 10, (start + part) * 360 - 10, k.accents[(i + r.randint(0, 2)) % 6], 16)
        start += part
    b.text(626, 318, 100, f"{r.randint(40, 95)} %", 18, 700, None, "center")
    for i, name in enumerate(("Web", "Shop")):
        b.dot(622, 430 + i * 26, 5, k.accents[i])
        b.text(636, 421 + i * 26, 100, name, 13, 400, k.muted)
    b.rect(208, 520, 552, 252, k.card, 18, "Table")
    for i in range(5):
        y = 540 + i * 45
        b.dot(242, y + 15, 14, b.accent(), "Avatar")
        b.text(268, y + 5, 140, r.choice(PEOPLE), 14, 600)
        b.text(410, y + 5, 120, r.choice(THINGS), 14, 400, k.muted)
        b.rect(540, y + 4, 74, 22, k.shades[i % 3], 11, "Status")
        b.text(650, y + 5, 90, f"{r.randint(12, 890)}.00", 14, 600, None, "right")
        if i:
            b.rect(228, y - 9, 512, 1, k.line, 0, "Line")


def calendar(b):
    k, r = b.look, b.rnd
    b.text(36, 30, 300, r.choice(("January", "March", "May", "July", "October")), 34, 700)
    b.text(36, 76, 200, "2027", 16, 500, k.muted)
    b.rect(640, 40, 124, 40, k.accents[0], 20, "Button")
    b.text(640, 50, 124, "New date", 14, 600, "#FFF6EA", "center")
    offset = r.randint(0, 4)
    for i in range(7):
        b.text(36 + i * 104, 120, 96, ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")[i], 13, 600, k.muted)
    for i in range(35):
        x, y = 36 + i % 7 * 104, 148 + i // 7 * 126
        b.rect(x, y, 96, 118, k.card if i % 7 < 5 else k.shades[2], 14, "Day")
        day = i - offset + 1
        if 1 <= day <= 31:
            b.text(x + 12, y + 10, 40, str(day), 14, 600)
        if r.random() < .5:
            b.rect(x + 8, y + 42, 80, 26, b.accent(), 8, "Event")
            b.text(x + 14, y + 47, 72, r.choice(PEOPLE), 11, 600, k.ground[0])
        if r.random() < .25:
            b.rect(x + 8, y + 74, 80, 26, k.line, 8, "Event")


def shop(b):
    k, r = b.look, b.rnd
    b.text(36, 32, 200, "Objects", 30, 700)
    for i, name in enumerate(("New", "Home", "Kitchen", "Sale")):
        b.text(430 + i * 86, 42, 80, name, 14, 500, k.text if i == 0 else k.muted)
    for i in range(6):
        x, y = 36 + i % 3 * 248, 104 + i // 3 * 344
        color = b.accent()
        b.rect(x, y, 232, 324, k.card, 22, "Card", shadow=[shadow("#000000", 0, 6, 18, opacity=.1)])
        b.rect(x + 10, y + 10, 212, 204, [gradient("linear", [(k.shades[0], 1, 0), (k.shades[1], 1, 1)])], 16, "Picture")
        cx, cy = x + 116, y + 118
        if i % 3 == 0:
            b.dot(cx, cy - 14, 46, color, "Shade")
            b.rect(cx - 5, cy + 26, 10, 48, k.muted, 4, "Foot")
            b.rect(cx - 34, cy + 72, 68, 9, k.muted, 4, "Base")
        elif i % 3 == 1:
            b.rect(cx - 40, cy - 60, 80, 74, color, 16, "Back")
            b.rect(cx - 48, cy + 8, 96, 20, color, 10, "Seat")
            for d in (-40, 32):
                b.rect(cx + d, cy + 26, 8, 52, k.muted, 4, "Leg")
        else:
            b.path(f"M{b.x + cx - 18:.1f},{b.y + cy - 70:.1f}L{b.x + cx + 18:.1f},{b.y + cy - 70:.1f}"
                   f"C{b.x + cx + 18:.1f},{b.y + cy - 30:.1f},{b.x + cx + 60:.1f},{b.y + cy - 10:.1f},{b.x + cx + 40:.1f},{b.y + cy + 74:.1f}"
                   f"L{b.x + cx - 40:.1f},{b.y + cy + 74:.1f}C{b.x + cx - 60:.1f},{b.y + cy - 10:.1f},{b.x + cx - 18:.1f},{b.y + cy - 30:.1f},{b.x + cx - 18:.1f},{b.y + cy - 70:.1f}Z",
                   (cx - 60, cy - 70, 120, 144), "Vase", fills=[fill(color)])
        b.text(x + 18, y + 230, 140, r.choice(THINGS), 17, 600)
        b.text(x + 18, y + 256, 140, f"{r.randint(19, 340)} €", 15, 400, k.muted)
        b.rect(x + 176, y + 268, 40, 40, k.text, 20, "Add")
        b.rect(x + 189, y + 287, 14, 2.5, k.ground[0], 1, "Plus")
        b.rect(x + 194.8, y + 281, 2.5, 14, k.ground[0], 1, "Plus")


def landing(b):
    k, r = b.look, b.rnd
    b.dot(52, 50, 14, k.accents[0], "Logo")
    b.text(76, 39, 120, r.choice(("Fjord", "Linde", "Kiosk", "Mosaic")), 18, 700)
    for i, name in enumerate(("Work", "Prices", "Journal")):
        b.text(430 + i * 90, 41, 80, name, 14, 500, k.muted)
    b.rect(690, 32, 78, 36, k.text, 18, "Button")
    b.text(690, 41, 78, "Sign in", 13, 600, k.ground[0], "center")
    title = r.choice((("Draw less.", "Say more."), ("Made for", "slow days."), ("A quieter", "way to plan."), ("Tools that", "stay sharp.")))
    b.text(40, 132, 460, title[0], 60, 700)
    b.text(40, 206, 460, title[1], 60, 700, k.accents[0] if k is not RED else k.accents[1])
    b.text(40, 304, 380, "Everything in one place, on your own device.", 17, 400, k.muted)
    b.rect(40, 356, 148, 52, k.accents[0], 26, "Button")
    b.text(40, 370, 148, "Try it now", 16, 600, "#FFF6EA", "center")
    b.rect(200, 356, 132, 52, k.card, 26, "Button", strokes=[stroke(k.line, 2, "inner")])
    b.text(200, 370, 132, "Watch", 16, 600, None, "center")
    for i in range(7):
        a = i / 7 * math.tau
        b.dot(622 + 96 * math.cos(a), 270 + 96 * math.sin(a), 30 + 10 * (i % 3), k.accents[i % 6], "Petal", opacity=.88)
    b.dot(622, 270, 42, k.card, "Center")
    for i in range(3):
        x = 40 + i * 244
        b.rect(x, 476, 232, 284, k.card, 24, "Card")
        b.rect(x + 22, 500, 48, 48, k.shades[i], 14, "Tile")
        b.ring(x + 46, 524, 11, 0, r.randint(120, 330), k.accents[i], 5)
        b.text(x + 22, 572, 190, ("Offline first", "Your own files", "Every device")[i], 19, 600)
        for j, w in enumerate((188, 170, 120)):
            b.rect(x + 22, 612 + j * 20, w, 8, k.line, 4, "Copy")
        b.text(x + 22, 706, 120, "Read more", 14, 600, k.accents[0] if k is not RED else k.text)


def kanban(b):
    k, r = b.look, b.rnd
    b.text(36, 30, 400, "Sprint " + str(r.randint(3, 60)), 30, 700)
    for i in range(4):
        b.dot(764 - 18 - i * 26, 50, 17, b.accent(), "Avatar", strokes=[stroke(k.ground[0], 3, "outer")])
    for c in range(3):
        x = 36 + c * 248
        b.rect(x, 100, 232, 664, k.shades[2], 22, "Column")
        b.dot(x + 26, 130, 6, k.accents[c])
        b.text(x + 40, 120, 120, ("To do", "Doing", "Done")[c], 15, 600)
        y = 156
        for _ in range(r.randint(3, 4)):
            tall = r.random() < .4
            h = 168 if tall else 124
            if y + h > 752:
                break
            b.rect(x + 12, y, 208, h, k.card, 16, "Card", shadow=[shadow("#000000", 0, 3, 10, opacity=.08)])
            top = y + 14
            if tall:
                b.rect(x + 22, y + 10, 188, 44, [gradient("linear", [(b.accent(), .9, 0), (b.accent(), .9, 1)], 0, 0, 1, 1)], 10, "Cover")
                top = y + 64
            b.text(x + 26, top, 180, r.choice(TASKS), 15, 600)
            b.rect(x + 26, top + 28, 140, 7, k.line, 3, "Copy")
            b.rect(x + 26, top + 42, 96, 7, k.line, 3, "Copy")
            b.rect(x + 26, y + h - 34, 58, 20, b.accent(), 10, "Tag")
            b.dot(x + 200, y + h - 24, 11, b.accent(), "Avatar")
            y += h + 12


def pattern(b):
    k, r = b.look, b.rnd
    b.rect(40, 40, 720, 720, k.shades[2], 20, "Ground")
    colors = r.sample(k.accents, 2) + [k.text, k.shades[1], k.line]
    for i in range(64):
        x, y = 40 + i % 8 * 90, 40 + i // 8 * 90
        kind, color = r.randint(0, 4), r.choice(colors)
        if kind == 0:
            b.dot(x + 45, y + 45, 45, color)
        elif kind == 1:
            b.rect(x, y, 90, 90, color)
        elif kind == 2:
            radii = [0, 0, 0, 0]
            radii[r.randint(0, 3)] = 90
            b.page.add(b._id(), "rect", "Quarter", b.x + x, b.y + y, 90, 90, b.id, fills=[fill(color)], r1=radii[0], r2=radii[1], r3=radii[2], r4=radii[3])
        elif kind == 3:
            px, py = b.x + x, b.y + y
            b.path(f"M{px},{py}L{px + 90},{py}L{px},{py + 90}Z" if r.random() < .5 else f"M{px + 90},{py}L{px + 90},{py + 90}L{px},{py + 90}Z",
                   (x, y, 90, 90), "Triangle", fills=[fill(color)])
        else:
            b.dot(x + 45, y + 45, 22, color)


def city(b):
    k, r = b.look, b.rnd
    b.rect(0, 0, 800, 800, k.shades[0], 0, "Land")
    b.path(f"M{b.x},{b.y + 520}C{b.x + 220},{b.y + 420},{b.x + 420},{b.y + 700},{b.x + 800},{b.y + 560}L{b.x + 800},{b.y + 660}"
           f"C{b.x + 440},{b.y + 800},{b.x + 220},{b.y + 540},{b.x},{b.y + 630}Z", (0, 420, 800, 380), "River", fills=[fill(k.accents[3], .35)])
    for i in range(7):
        y = 40 + i * 116 + r.randint(-12, 12)
        b.path(f"M{b.x},{b.y + y}L{b.x + 800},{b.y + y + r.randint(-60, 60)}", (0, y, 800, 1), "Street", strokes=[stroke(k.ground[0], r.choice((5, 9, 14)))])
        x = 50 + i * 116 + r.randint(-12, 12)
        b.path(f"M{b.x + x},{b.y}L{b.x + x + r.randint(-60, 60)},{b.y + 800}", (x, 0, 1, 800), "Street", strokes=[stroke(k.ground[0], r.choice((5, 9, 14)))])
    for _ in range(26):
        b.rect(r.randint(10, 740), r.randint(10, 740), r.randint(18, 54), r.randint(18, 54), k.line, 4, "House", opacity=.8)
    b.path(f"M{b.x + 120},{b.y + 640}C{b.x + 260},{b.y + 420},{b.x + 380},{b.y + 520},{b.x + 470},{b.y + 330}S{b.x + 640},{b.y + 240},{b.x + 680},{b.y + 130}".replace("S", "C" + f"{b.x + 510},{b.y + 250},"),
           (120, 130, 560, 510), "Route", strokes=[stroke(k.accents[0] if k is not RED else k.text, 8, strokeCapStart="round", strokeCapEnd="round")])
    b.dot(120, 640, 14, k.card, "Start", strokes=[stroke(k.text, 6, "inner")])
    b.dot(680, 130, 20, k.accents[0] if k is not RED else k.text, "End")
    b.rect(36, 36, 316, 128, k.card, 24, "Card", shadow=[shadow("#000000", 0, 10, 26, opacity=.18)])
    b.text(60, 58, 260, r.choice(("To the harbor", "To the station", "Back home")), 20, 700)
    b.text(60, 92, 200, f"{r.randint(6, 48)} min by bike", 15, 400, k.muted)
    b.rect(60, 126, 268, 8, k.line, 4, "Way")
    b.rect(60, 126, r.randint(40, 230), 8, k.accents[1], 4, "Progress")


# --- Narrow boards -----------------------------------------------------------

def bars(b):
    """Clock, signal and battery at the top of a phone."""
    b.text(28, 18, 80, f"{b.rnd.randint(7, 21)}:{b.rnd.randint(10, 59)}", 14, 600)
    for i in range(3):
        b.rect(312 + i * 6, 30 - i * 3, 4, 4 + i * 3, b.look.text, 1, "Signal")
    b.rect(336, 22, 24, 12, b.look.text, 4, "Battery")


def player(b):
    k, r = b.look, b.rnd
    bars(b)
    one, two = r.sample(k.accents, 2)
    b.rect(35, 76, 320, 320, [gradient("linear", [(one, 1, 0), (two, 1, 1)], 0, 0, 1, 1)], 32, "Cover", shadow=[shadow(one, 0, 18, 34, opacity=.35)])
    for i in range(4):
        b.dot(195, 236, 130 - i * 30, k.ground[0], "Groove", opacity=.16)
    b.text(35, 428, 320, r.choice(SONGS), 28, 700, None, "center")
    b.text(35, 470, 320, r.choice(PEOPLE) + " & the band", 16, 400, k.muted, "center")
    here = r.randint(8, 30)
    for i, v in enumerate(b.values(40, .12)):
        b.rect(35 + i * 8, 552 - 26 * v, 4, 52 * v, k.text if i < here else k.line, 2, "Wave")
    b.text(35, 592, 60, f"1:{r.randint(10, 59)}", 13, 500, k.muted)
    b.text(295, 592, 60, f"3:{r.randint(10, 59)}", 13, 500, k.muted, "right")
    b.dot(195, 684, 40, k.text, "Play")
    x, y = b.x + 184, b.y + 666
    b.path(f"M{x},{y}L{x + 30},{y + 18}L{x},{y + 36}Z", (184, 666, 30, 36), "Triangle", fills=[fill(k.ground[0])])
    for side in (-1, 1):
        b.dot(195 + side * 92, 684, 24, k.card, "Skip")
        b.rect(188 + side * 92, 676, 5, 16, k.text, 2, "Mark")
        b.rect(198 + side * 92, 676, 5, 16, k.text, 2, "Mark")


def chat(b):
    k, r = b.look, b.rnd
    bars(b)
    b.dot(54, 86, 22, b.accent(), "Avatar")
    b.text(90, 66, 200, r.choice(PEOPLE), 18, 700)
    b.text(90, 90, 200, "online", 13, 400, k.muted)
    y = 136
    while y < 650:
        mine = r.random() < .5
        line = r.choice(LINES)
        w = max(76, 40 + len(line) * 8)
        h = r.choice((44, 44, 66))
        x = 366 - w if mine else 24
        b.rect(x, y, w, h, k.accents[0] if mine and k is not RED else k.accents[3] if mine else k.card, 20, "Bubble")
        b.text(x + 16, y + 12, w - 20, line, 14, 400, "#FFF6EA" if mine else None)
        if h > 50:
            b.rect(x + 16, y + 42, (w - 32) * .7, 6, k.line, 3, "Copy")
        y += h + 12
    b.rect(24, 728, 342, 48, k.card, 24, "Input")
    b.text(44, 742, 200, "Message", 15, 400, k.muted)
    b.dot(342, 752, 18, k.accents[1], "Send")


def inbox(b):
    k, r = b.look, b.rnd
    bars(b)
    b.text(24, 60, 200, "Inbox", 32, 700)
    b.rect(24, 114, 342, 44, k.card, 14, "Search")
    b.text(62, 126, 200, "Search", 15, 400, k.muted)
    b.ring(46, 135, 7, 0, 359, k.muted, 2.5)
    for i in range(8):
        y = 178 + i * 76
        b.dot(48, y + 26, 22, b.accent(), "Avatar")
        b.text(82, y + 6, 160, r.choice(PEOPLE), 16, 600)
        b.text(82, y + 29, 210, r.choice(LINES), 14, 400, k.muted)
        b.text(306, y + 8, 60, f"{r.randint(8, 20)}:{r.randint(10, 59)}", 12, 500, k.muted, "right")
        if r.random() < .4:
            b.dot(356, y + 38, 5, k.accents[0] if k is not RED else k.text, "New")
        b.rect(82, y + 64, 284, 1, k.line, 0, "Line")


def weather(b):
    k, r = b.look, b.rnd
    bars(b)
    b.text(24, 70, 342, r.choice(("Lisbon", "Oslo", "Trieste", "Bergen", "Porto")), 24, 600, None, "center")
    b.text(24, 100, 342, f"{r.randint(4, 31)}°", 96, 700, None, "center")
    b.dot(300, 128, 26, k.accents[2] if k is not RED else k.accents[1], "Sun")
    b.rect(24, 252, 342, 150, k.card, 24, "Hours")
    for i, v in enumerate(b.values(6, .2, .9)):
        x = 38 + i * 54
        b.text(x, 266, 44, f"{9 + i * 2}", 13, 500, k.muted, "center")
        b.rect(x + 17, 296 + 50 * (1 - v), 10, 14 + 40 * v, k.accents[i % 3], 5, "Range")
        b.text(x, 366, 44, f"{r.randint(8, 28)}°", 14, 600, None, "center")
    b.rect(24, 420, 342, 340, k.card, 24, "Days")
    for i in range(7):
        y = 436 + i * 45
        low, wide = r.randint(0, 40), r.randint(50, 90)
        b.text(44, y + 6, 60, ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")[i], 15, 600)
        b.dot(118, y + 16, 8, k.accents[2] if i % 3 else k.muted, "Sky")
        b.rect(160, y + 13, 140, 6, k.line, 3, "Scale")
        b.rect(160 + low, y + 13, wide, 6, k.accents[0] if k is not RED else k.text, 3, "Range")
        b.text(310, y + 6, 40, f"{r.randint(9, 30)}°", 15, 500, None, "right")


def rings(b):
    k, r = b.look, b.rnd
    bars(b)
    b.text(24, 60, 200, "Today", 32, 700)
    b.rect(24, 118, 342, 300, k.card, 28, "Card")
    for i in range(3):
        radius = 108 - i * 28
        b.ring(195, 268, radius, 0, 359.5, k.line, 18)
        b.ring(195, 268, radius, 0, r.randint(120, 340), k.accents[i], 18)
    for i, name in enumerate(("Steps", "Water", "Sleep")):
        x = 24 + i * 118
        b.rect(x, 434, 106, 112, k.card, 22, "Card")
        b.dot(x + 24, 460, 8, k.accents[i])
        b.text(x + 16, 478, 80, name, 13, 500, k.muted)
        b.text(x + 16, 498, 80, str(r.randint(3, 99)), 26, 700)
    b.rect(24, 562, 342, 200, k.card, 28, "Pulse")
    b.text(44, 578, 160, "Pulse", 15, 600)
    b.curve(44, 616, 302, 116, b.values(9), k.accents[0] if k is not RED else k.text, 4, k.accents[0])


def bank(b):
    k, r = b.look, b.rnd
    bars(b)
    b.text(24, 60, 200, "Accounts", 30, 700)
    one, two = r.sample(k.accents, 2)
    b.rect(24, 116, 342, 200, [gradient("linear", [(one, 1, 0), (two, 1, 1)], 0, 0, 1, 1)], 26, "Card", shadow=[shadow("#000000", 0, 12, 26, opacity=.2)])
    b.text(48, 138, 200, "Balance", 14, 500, "#FFF6EA")
    b.text(48, 160, 280, f"{r.randint(1, 9)},{r.randint(100, 999)}.{r.randint(10, 99)} €", 32, 700, "#FFF6EA")
    for i in range(4):
        b.rect(48 + i * 60, 276, 44, 8, "#FFF6EA", 4, "Digits", opacity=.7)
    for i, name in enumerate(("Send", "Get", "Split", "More")):
        x = 24 + i * 88
        b.dot(x + 39, 366, 26, k.card, "Button")
        b.ring(x + 39, 366, 9, 30 * i, 30 * i + 250, k.accents[i], 4)
        b.text(x, 398, 78, name, 13, 500, k.muted, "center")
    b.text(24, 440, 200, "Lately", 18, 600)
    for i in range(6):
        y = 474 + i * 51
        b.rect(24, y, 40, 40, k.shades[i % 3], 12, "Tile")
        b.dot(44, y + 20, 8, b.accent(), "Sign")
        b.text(78, y + 2, 150, r.choice(THINGS), 15, 600)
        b.text(78, y + 22, 150, r.choice(PEOPLE), 13, 400, k.muted)
        b.text(256, y + 10, 110, f"-{r.randint(2, 180)}.{r.randint(10, 99)}", 15, 600, None, "right")


WIDE = [dashboard, calendar, shop, landing, kanban, pattern, city]
NARROW = [player, chat, inbox, weather, rings, bank]


# --- The picture from far away -----------------------------------------------

def _dashes():
    """The dashes of tool/icon/icon.svg as points along them."""
    corner = [(lambda t, cx=cx, cy=cy, a=a: (cx + 40 * math.cos(a + t * math.pi / 2), cy + 40 * math.sin(a + t * math.pi / 2)))
              for cx, cy, a in ((290, 290, math.pi), (614, 290, -math.pi / 2), (290, 614, math.pi / 2))]
    points = [f(t / 12) for f in corner for t in range(13)]
    for (x0, y0), (x1, y1) in (((250, 316), (250, 290)), ((290, 250), (316, 250)), ((430, 250), (474, 250)), ((588, 250), (614, 250)),
                               ((654, 290), (654, 316)), ((250, 430), (250, 474)), ((250, 588), (250, 614)), ((290, 654), (316, 654)),
                               ((654, 430), (654, 440)), ((430, 654), (440, 654))):
        points += [(x0 + (x1 - x0) * t / 10, y0 + (y1 - y0) * t / 10) for t in range(11)]
    return points


def looks(columns, rows):
    """Which colors every field has, so that all of them together show the icon."""
    dashes = _dashes()
    pointer = [(516, 516), (826, 634), (694, 694), (634, 826)]
    # The frame of the icon goes from 210 to 694. Its edge is the edge of a field,
    # and five dashes and gaps fit into 17 fields.
    ring = max(5, round(min(columns, rows) * .61))
    scale = 484 / ring
    all_ = math.ceil(648 / scale)
    left, top = 210 - (columns - all_) // 2 * scale, 210 - (rows - all_) // 2 * scale

    def is_red(x, y):
        inside = False
        for (x0, y0), (x1, y1) in zip(pointer, pointer[1:] + pointer[:1]):
            if (y0 > y) != (y1 > y) and x < (x1 - x0) * (y - y0) / (y1 - y0) + x0:
                inside = not inside
            t = max(0, min(1, ((x - x0) * (x1 - x0) + (y - y0) * (y1 - y0)) / ((x1 - x0) ** 2 + (y1 - y0) ** 2)))
            if math.hypot(x - x0 - t * (x1 - x0), y - y0 - t * (y1 - y0)) < 32:
                return True
        return inside

    out = []
    for row in range(rows):
        for column in range(columns):
            hits = {"red": 0, "ink": 0}
            for i in range(16):
                x = left + (column + (i % 4 + .5) / 4) * scale
                y = top + (row + (i // 4 + .5) / 4) * scale
                if is_red(x, y):
                    hits["red"] += 1
                elif any(math.hypot(x - a, y - c) < 40 for a, c in dashes):
                    hits["ink"] += 1
            out.append(RED if hits["red"] >= 7 else INK if hits["ink"] >= 7 else PAPER)
    return out


def build(out, columns=44, rows=28):
    page = Page(PAGE, f"{columns} x {rows}", 0)
    rnd = random.Random(7)
    count = 0
    for i, look in enumerate(looks(columns, rows)):
        x, y = i % columns * PITCH, i // columns * PITCH
        if rnd.random() < .6:
            draw = rnd.choice(WIDE)
            draw(Board(page, look, rnd, draw.__name__.capitalize(), x, y, SIZE, SIZE))
            count += 1
        else:
            for j, draw in enumerate(rnd.sample(NARROW, 2)):
                draw(Board(page, look, rnd, draw.__name__.capitalize(), x + j * (SIZE - 390), y, 390, SIZE))
                count += 1
    features = ["components/v2", "fdata/shape-data-type"]
    name = "Stress test"
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
        def w(path, data):
            z.writestr(zipfile.ZipInfo(path, (2026, 1, 1, 0, 0, 0)), json.dumps(data, ensure_ascii=False, separators=(",", ":")),
                       zipfile.ZIP_DEFLATED)
        w("manifest.json", dict(type="penpot/export-files", version=1, generatedBy="punktir/stress",
                                files=[dict(id=FILE, name=name, features=features)], relations=[]))
        w(f"files/{FILE}.json", dict(id=FILE, name=name, features=features, revn=1, vern=0, version=67, isShared=False,
                                     options=dict(componentsV2=True)))
        w(f"files/{FILE}/pages/{PAGE}.json", dict(id=PAGE, name=page.name, index=0, options={}, background="#EDE4D3"))
        for sid, o in page.objects.items():
            w(f"files/{FILE}/pages/{PAGE}/{sid}.json", o)
    print(f"{out}: {count} boards, {len(page.objects) - 1} layers")
    return page


if __name__ == "__main__":
    build(sys.argv[1], *(int(n) for n in sys.argv[2:4]))
