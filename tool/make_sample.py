#!/usr/bin/env python3
"""Creates test/sample.penpot: the plant app that the pictures in the README
show. Usage: python3 tool/make_sample.py"""
import json
import math
import os
import zipfile

from make_demo import ROOT, Page, fill, gradient, shadow, stroke, uid

OUT = os.path.join(os.path.dirname(__file__), "..", "test", "sample.penpot")
FILE, SCREENS, PARTS = uid("sample"), uid("sample-screens"), uid("sample-parts")
CARD = uid("sample-card")

CREAM, PAPER, INK, GRAY = "#F7F2E8", "#FFFFFF", "#1D2A21", "#6F7A6C"
FOREST, LEAF, MOSS, MINT = "#1F4A35", "#4F9A63", "#8DBF7F", "#DDEBD3"
CLAY, SAND, SUN = "#E2744A", "#F1DFC8", "#F4B544"


def round_(r):
    return dict(r1=r, r2=r, r3=r, r4=r)


def flex(direction, gap=0, pad=(0, 0, 0, 0), justify="start", align="center"):
    top, right, bottom, left = pad
    simple = top == bottom and left == right
    return dict(
        layout="flex", layoutFlexDir=direction, layoutWrapType="nowrap",
        layoutGapType="multiple", layoutGap=dict(rowGap=gap, columnGap=gap),
        layoutPaddingType="simple" if simple else "multiple",
        layoutPadding=dict(p1=top, p2=right, p3=bottom, p4=left),
        layoutJustifyContent=justify, layoutJustifyItems="start",
        layoutAlignItems=align, layoutAlignContent="stretch",
        layoutItemHSizing="fix", layoutItemVSizing="fix")


def link(target, kind="slide", way="left"):
    animation = dict(animationType=kind, duration=300, easing="ease-in-out")
    if kind == "slide":
        animation.update(way="in", direction=way, offsetEffect=False)
    return dict(interactions=[dict(eventType="click", actionType="navigate", preserveScroll=False,
                                   destination=target, animation=animation)])


class Screen:
    """A board with shorter calls, positions count from its corner."""

    def __init__(self, page, name, x, y, w, h, **kw):
        self.page, self.name, self.x, self.y = page, name, x, y
        self.n = 0
        self.id = page.add(uid("sample" + page.name + name), "frame", name, x, y, w, h, shapes=[],
                           **{"fills": [fill(CREAM)], "showContent": False, **round_(40), **kw})

    def _id(self, name):
        self.n += 1
        return uid(f"sample{self.page.name}{self.name}{name}{self.n}")

    def add(self, kind, name, x, y, w, h, parent=None, rot=0, **kw):
        if kind in ("frame", "group"):
            kw = {"shapes": [], **({"showContent": False} if kind == "frame" else {}), **kw}
        return self.page.add(self._id(name), kind, name, self.x + x, self.y + y, w, h, parent or self.id, rot, **kw)

    def text(self, name, x, y, w, h, text, size, weight=400, color=INK, parent=None, **kw):
        sid = self.page.text(f"{self.name}{name}{self.n}", self.x + x, self.y + y, w, h, text, parent or self.id,
                             size, weight, color, **kw)
        self.n += 1
        self.page.objects[sid]["name"] = name
        return sid

    def path(self, name, points, parent=None, **kw):
        """`points` are commands of a path: ("M", x, y), ("C", …), ("Z",)."""
        flat = [(p[i] + self.x, p[i + 1] + self.y) for p in points for i in range(1, len(p), 2)]
        xs, ys = [p[0] for p in flat], [p[1] for p in flat]
        text = "".join(p[0] + " ".join(
            f"{v + (self.x if i % 2 == 0 else self.y):.2f}" for i, v in enumerate(p[1:])) for p in points)
        return self.page.add(self._id(name), "path", name, min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys),
                             parent or self.id, content=text, **kw)

    def leaf(self, x, y, angle, length, width, color, vein=None, parent=None):
        """Starts at (x, y) and grows into the direction of `angle`, 0 is up."""
        a = math.radians(angle)

        def at(along, aside):
            return (x + math.sin(a) * along + math.cos(a) * aside, y - math.cos(a) * along + math.sin(a) * aside)

        self.path("Leaf", [("M", x, y), ("C", *at(length * .2, -width * .75), *at(length * .75, -width * .6), *at(length, 0)),
                           ("C", *at(length * .75, width * .6), *at(length * .2, width * .75), x, y), ("Z",)],
                  parent, fills=color if isinstance(color, list) else [fill(color)])
        if vein:
            self.path("Vein", [("M", *at(length * .08, 0)), ("L", *at(length * .82, 0))], parent,
                      strokes=[stroke(vein, max(1.5, length / 60), "center", strokeCapStart="round", strokeCapEnd="round")])

    def pot(self, x, y, w, h, color, rim, parent=None):
        s, r = w * .14, w * .13
        self.path("Pot", [("M", x, y), ("L", x + w, y), ("L", x + w - s * .8, y + h - r),
                          ("C", x + w - s, y + h - r * .3, x + w - s - r * .4, y + h, x + w - s - r, y + h), ("L", x + s + r, y + h),
                          ("C", x + s + r * .4, y + h, x + s, y + h - r * .3, x + s * .8, y + h - r), ("Z",)],
                  parent, fills=color)
        e = w * .06
        self.add("rect", "Rim", x - e, y - e * 1.4, w + 2 * e, e * 3.4, parent, fills=[fill(rim)], **round_(e * 1.4))


def plant(s, x, y, size, parent, leaves):
    """A plant in a pot, (x, y) is the middle of the rim."""
    for angle, length, width, color, vein in leaves:
        s.leaf(x + angle * size / 900, y, angle, length * size, width * size, color, vein, parent)
    s.pot(x - .26 * size, y, .52 * size, .46 * size, [gradient("linear", [("#EE8A5E", 1, 0), ("#C9582F", 1, 1)], 0, 0, 1, 1)],
          "#D9693F", parent)


BUSH = [(-62, .78, .30, "#3E8455", "#2C6B43"), (60, .80, .30, "#3E8455", "#2C6B43"), (-34, 1.0, .34, LEAF, "#3B7F4E"),
        (36, .98, .34, LEAF, "#3B7F4E"), (0, 1.12, .36, "#6DB37A", "#4F9A63")]
FAN = [(-50, .85, .16, "#2F7A57", None), (50, .85, .16, "#2F7A57", None), (-26, 1.05, .16, "#3F9168", None),
       (26, 1.05, .16, "#3F9168", None), (0, 1.15, .16, "#57A97E", None)]
SPIKES = [(-24, .8, .13, "#5D9B4C", None), (24, .8, .13, "#5D9B4C", None), (-10, 1.05, .13, "#79B565", None),
          (12, 1.0, .13, "#79B565", None)]


def card(s, x, y, name, hint, amount, tint, leaves, main=False, parent=None, **kw):
    """The component “Plant card”. Copies know the parts of the main one."""
    page, card_id = s.page, None
    before = len(page.objects)
    card_id = s.add("frame", "Plant card", x, y, 327, 76, parent, fills=[fill(PAPER)], **round_(22),
                    **flex("row", 14, (12, 16, 12, 12)), shadow=[shadow(FOREST, 0, 6, 18, opacity=.08)], **kw)
    ax, ay = x + 12, y + 12
    b = s.add("frame", "Picture", ax, ay, 52, 52, card_id, fills=[fill(tint)], **round_(16))
    plant(s, ax + 26, ay + 31, 25, b, leaves)
    t = s.add("frame", "Labels", x + 78, y + 17, 161, 42, card_id, fills=[], **flex("column", 2, align="start"))
    s.text("Name", x + 78, y + 17, 161, 21, name, 16, 600, parent=t)
    s.text("Hint", x + 78, y + 40, 161, 18, hint, 13, 400, GRAY, t)
    p = s.add("frame", "Amount", x + 253, y + 24, 58, 28, card_id, fills=[fill(MINT)], **round_(14),
              **flex("row", 0, (6, 0, 6, 0), "center"))
    s.text("Milliliters", x + 253, y + 30, 58, 16, amount, 12, 600, FOREST, p, align="center")
    parts = list(page.objects)[before:]
    if main:
        card.parts = parts
        page.objects[card_id].update(componentId=CARD, componentFile=FILE, componentRoot=True, mainInstance=True)
    else:
        for own, origin in zip(parts, card.parts):
            page.objects[own]["shapeRef"] = origin
        page.objects[card_id].update(componentId=CARD, componentFile=FILE, componentRoot=True)
    return card_id


def tab_bar(s, active, targets):
    bar = s.add("frame", "Tab bar", 24, 718, 327, 64, fills=[fill(INK)], **round_(32),
                **flex("row", 0, (8, 10, 8, 10), "space-between"))
    for i, name in enumerate(("Today", "Plants", "Week", "Profile")):
        x = 34 + i * 86.33
        on = i == active
        item = s.add("frame", name, x, 726, 48, 48, bar, fills=[fill(CLAY)] if on else [], **round_(24),
                     **(link(targets[name]) if targets.get(name) and not on else {}))
        color, w = (PAPER if on else "#93A296"), 2.2
        line = [stroke(color, w, "center", strokeCapStart="round", strokeCapEnd="round")]
        cx, cy = x + 24, 750
        if name == "Today":
            s.path("Drop", [("M", cx, cy - 10), ("C", cx + 5, cy - 4, cx + 8, cy, cx + 8, cy + 3),
                            ("C", cx + 8, cy + 8, cx + 4, cy + 11, cx, cy + 11),
                            ("C", cx - 4, cy + 11, cx - 8, cy + 8, cx - 8, cy + 3),
                            ("C", cx - 8, cy, cx - 5, cy - 4, cx, cy - 10), ("Z",)], item, strokes=line)
        elif name == "Plants":
            s.leaf(cx - 6, cy + 8, 38, 21, 12, [], None, item)
            s.page.objects[list(s.page.objects)[-1]]["strokes"] = line
        elif name == "Week":
            s.add("rect", "Calendar", cx - 9, cy - 8, 18, 17, item, strokes=line, **round_(4))
            s.path("Line", [("M", cx - 9, cy - 2), ("L", cx + 9, cy - 2)], item, strokes=line)
        else:
            s.add("circle", "Head", cx - 4.5, cy - 9, 9, 9, item, strokes=line)
            s.path("Shoulders", [("M", cx - 8, cy + 9), ("C", cx - 7, cy + 2, cx + 7, cy + 2, cx + 8, cy + 9)], item, strokes=line)


def build():
    parts = Page(PARTS, "Components", 1)
    holder = Screen(parts, "Cards", 0, 0, 407, 156, **round_(24))
    main = card(holder, 40, 40, "Fern", "Mist the leaves", "50 ml", MINT, FAN, main=True)

    p = Page(SCREENS, "Screens", 0)
    ids = {n: uid("sample" + "Screens" + n) for n in ("Today", "Details", "Week")}

    s = Screen(p, "Today", 455, 0, 375, 812)
    s.text("Greeting", 24, 60, 220, 20, "Good morning, Mia", 14, 500, GRAY)
    s.text("Title", 24, 82, 270, 78, "Four plants\nare thirsty", 32, 700)
    a = s.add("frame", "Avatar", 307, 60, 44, 44, fills=[gradient("linear", [(SUN, 1, 0), (CLAY, 1, 1)], 0, 0, 1, 1)], **round_(22))
    s.add("circle", "Face", 321, 70, 16, 16, a, fills=[fill(PAPER)])
    s.add("circle", "Body", 314, 89, 30, 30, a, fills=[fill(PAPER)])
    h = s.add("frame", "Next up", 24, 184, 327, 184, **round_(30), **link(ids["Details"]),
              fills=[gradient("linear", [("#2C6A4B", 1, 0), (FOREST, 1, 1)], 0, 0, 1, 1)],
              shadow=[shadow(FOREST, 0, 16, 32, -6, .35)])
    s.add("circle", "Sun", 207, 204, 150, 150, h, fills=[fill(SUN, .22)])
    plant(s, 282, 304, 92, h, BUSH)
    s.text("Kind", 46, 206, 140, 16, "Today", 12, 600, MOSS, h, transform="uppercase")
    s.text("Plant", 46, 224, 160, 32, "Peace lily", 24, 700, PAPER, h)
    s.text("Place", 46, 258, 160, 18, "250 ml, north window", 13, 400, "#C9DEC6", h)
    b = s.add("frame", "Button", 46, 306, 104, 40, h, fills=[fill(CLAY)], **round_(20), **flex("row", 0, (10, 0, 10, 0), "center"))
    s.text("Label", 46, 316, 104, 20, "Water", 14, 600, PAPER, b, align="center")
    s.text("Later today", 24, 392, 160, 24, "Later today", 18, 600)
    s.text("See all", 271, 395, 80, 18, "See all", 13, 600, CLAY, align="right")
    rows = s.add("frame", "List", 24, 428, 327, 252, fills=[], showContent=True, **flex("column", 12, align="start"))
    card(s, 24, 428, "Fern", "Mist the leaves", "50 ml", MINT, FAN, parent=rows)
    card(s, 24, 516, "Aloe vera", "Soil is dry", "80 ml", SAND, SPIKES, parent=rows)
    card(s, 24, 604, "Rubber fig", "Every nine days", "200 ml", "#E4E9F2", BUSH, parent=rows)
    tab_bar(s, 0, ids)

    s = Screen(p, "Details", 910, 0, 375, 812)
    top = s.add("frame", "Picture", 0, 0, 375, 430, fills=[gradient("linear", [("#CFE5C5", 1, 0), ("#F3E3C3", 1, 1)])])
    s.add("circle", "Sun", 62, 66, 250, 250, top, fills=[gradient("radial", [("#FFF6DC", 1, 0), (SUN, .55, 1)], .5, .5, .5, 1, 1)])
    plant(s, 187, 272, 206, top, BUSH)
    b = s.add("frame", "Back", 24, 56, 44, 44, fills=[fill(PAPER)], **round_(22), **link(ids["Today"], way="right"),
              shadow=[shadow(FOREST, 0, 4, 12, opacity=.12)])
    s.path("Arrow", [("M", 49, 70), ("L", 41, 78), ("L", 49, 86)], b,
           strokes=[stroke(INK, 2.4, "center", strokeCapStart="round", strokeCapEnd="round")])
    c = s.add("frame", "Sheet", 0, 396, 375, 416, fills=[fill(CREAM)], r1=36, r2=36, r3=0, r4=0)
    s.text("Name", 24, 426, 220, 40, "Peace lily", 30, 700, parent=c)
    s.text("Latin", 24, 466, 260, 20, "Spathiphyllum, three years old", 14, 400, GRAY, c)
    row = s.add("frame", "Facts", 24, 506, 327, 92, c, fills=[], **flex("row", 12))
    for i, (label, value, color) in enumerate((("Water", "250 ml", "#DCE9F5"), ("Light", "Half shade", "#FBEBC8"), ("Warmth", "18–24 °C", "#F9DDD0"))):
        x = 24 + i * 113
        f = s.add("frame", label, x, 506, 101, 92, row, fills=[fill(color)], **round_(22), **flex("column", 4, (18, 14, 18, 14), "center", "start"))
        s.text("Label", x + 14, 531, 73, 18, label, 12, 500, GRAY, f)
        s.text("Value", x + 14, 553, 80, 20, value, 14, 600, INK, f)
    s.text("Care", 24, 622, 200, 24, "Care", 18, 600, parent=c)
    s.text("Notes", 24, 650, 327, 60, "Turn it a little every week, so that it grows evenly. "
           "Wipe the leaves with a damp cloth once a month.", 14, 400, GRAY, c)
    b = s.add("frame", "Button", 24, 726, 327, 56, c, fills=[fill(FOREST)], **round_(28), **flex("row", 0, (16, 0, 16, 0), "center"))
    s.text("Label", 24, 743, 327, 22, "Water now", 16, 600, PAPER, b, align="center")

    s = Screen(p, "Week", 0, 0, 375, 812)
    s.text("Month", 24, 60, 220, 20, "December", 14, 500, GRAY)
    s.text("Title", 24, 82, 270, 42, "Your week", 32, 700)
    days = s.add("frame", "Days", 24, 146, 327, 68, fills=[], **flex("row", 5))
    for i, d in enumerate("MTWTFSS"):
        x, on = 24 + i * 47, i == 2
        f = s.add("frame", f"Day {i + 21}", x, 146, 42, 68, days, fills=[fill(FOREST if on else PAPER)], **round_(21),
                  **flex("column", 6, (13, 0, 13, 0), "center"))
        s.text("Weekday", x, 159, 42, 16, d, 12, 500, MOSS if on else GRAY, f, align="center")
        s.text("Number", x, 181, 42, 20, str(i + 21), 15, 600, PAPER if on else INK, f, align="center")
    k = s.add("frame", "Chart", 24, 234, 327, 214, fills=[fill(PAPER)], **round_(28), shadow=[shadow(FOREST, 0, 6, 18, opacity=.08)])
    s.text("Caption", 44, 252, 150, 18, "Water per day", 13, 500, GRAY, k)
    s.text("Sum", 44, 270, 180, 32, "2.4 liters", 24, 700, parent=k)
    for i, v in enumerate((44, 70, 104, 30, 58, 86, 20)):
        x = 46 + i * 42
        s.add("rect", "Bar", x, 428 - v, 30, v, k, **round_(10),
              fills=[gradient("linear", [("#F08C5F", 1, 0), (CLAY, 1, 1)]) if i == 2 else fill(MINT)])
    s.text("Next", 24, 470, 200, 24, "Wednesday", 18, 600)
    rows = s.add("frame", "List", 24, 506, 327, 164, fills=[], showContent=True, **flex("column", 12, align="start"))
    card(s, 24, 506, "Peace lily", "North window", "250 ml", "#DCE9F5", BUSH, parent=rows)
    card(s, 24, 594, "Aloe vera", "Kitchen", "80 ml", SAND, SPIKES, parent=rows)
    tab_bar(s, 2, ids)

    for page in (p, parts):
        for shape in page.objects.values():
            if shape.get("layout") == "flex":
                # The first one in a layout is the uppermost layer.
                shape["shapes"].reverse()
            if shape["type"] == "frame" and shape["parentId"] != ROOT and "interactions" not in shape:
                # Like boards that Penpot creates inside of others.
                shape["hideInViewer"] = True

    features = ["components/v2", "fdata/shape-data-type"]
    flow = uid("sample-flow")
    with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as z:
        def w(path, data):
            z.writestr(zipfile.ZipInfo(path, (2026, 1, 1, 0, 0, 0)), json.dumps(data, indent=2, ensure_ascii=False),
                       zipfile.ZIP_DEFLATED)
        w("manifest.json", dict(type="penpot/export-files", version=1, generatedBy="punktir/sample",
                                files=[dict(id=FILE, name="Plant care", features=features)], relations=[]))
        w(f"files/{FILE}.json", dict(id=FILE, name="Plant care", features=features, revn=1, vern=0, version=67,
                                     isShared=False, options=dict(componentsV2=True)))
        for page in (p, parts):
            meta = dict(id=page.id, name=page.name, index=page.index, options={})
            if page is p:
                meta.update(background="#E8E9EA", flows={flow: dict(id=flow, name="Watering", startingFrame=ids["Today"])})
            w(f"files/{FILE}/pages/{page.id}.json", meta)
            for sid, o in page.objects.items():
                w(f"files/{FILE}/pages/{page.id}/{sid}.json", o)
        w(f"files/{FILE}/components/{CARD}.json", dict(id=CARD, name="Plant card", path="", mainInstanceId=main,
                                                       mainInstancePage=PARTS))
        for name, color in (("Forest", FOREST), ("Leaf", LEAF), ("Mint", MINT), ("Clay", CLAY), ("Sun", SUN), ("Cream", CREAM), ("Ink", INK)):
            cid = uid("sample-color" + name)
            w(f"files/{FILE}/colors/{cid}.json", dict(id=cid, name=name, path="", color=color, opacity=1))
    print(OUT, len(p.objects) + len(parts.objects), "shapes")


if __name__ == "__main__":
    build()
