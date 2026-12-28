#!/usr/bin/env python3
"""Creates assets/demo.penpot: a small file with everything the renderer can
draw. Usage: python3 tool/make_demo.py"""
import json
import math
import os
import struct
import uuid
import zipfile
import zlib

ROOT = "00000000-0000-0000-0000-000000000000"
NS = uuid.UUID("6f0d2c1e-7a55-4c0e-9d1a-3b5a5f0c9e10")
OUT = os.path.join(os.path.dirname(__file__), "..", "assets", "demo.penpot")
_n = 0


def uid(name):
    return str(uuid.uuid5(NS, name))


FILE, PAGE1, PAGE2 = uid("file"), uid("page-1"), uid("page-2")
MEDIA, OBJ = uid("media"), uid("object")
IDENT = dict(a=1.0, b=0.0, c=0.0, d=1.0, e=0.0, f=0.0)


def fill(color, opacity=1):
    return dict(fillColor=color, fillOpacity=opacity)


def gradient(kind, stops, sx=0.5, sy=0, ex=0.5, ey=1, width=1):
    return dict(fillOpacity=1, fillColorGradient=dict(
        type=kind, startX=sx, startY=sy, endX=ex, endY=ey, width=width,
        stops=[dict(color=c, opacity=o, offset=p) for c, o, p in stops]))


def stroke(color, width, alignment="center", style="solid", **kw):
    return dict(strokeColor=color, strokeOpacity=1, strokeWidth=width,
                strokeAlignment=alignment, strokeStyle=style, **kw)


def shadow(color, x, y, blur, spread=0, opacity=1, style="drop-shadow"):
    return dict(id=uid(f"shadow{color}{x}{y}{blur}{style}"), style=style, offsetX=x, offsetY=y,
                blur=blur, spread=spread, hidden=False, color=dict(color=color, opacity=opacity))


class Page:
    def __init__(self, pid, name, index):
        self.id, self.name, self.index = pid, name, index
        self.objects = {}
        self.add(ROOT, "frame", "Root Frame", 0, 0, 0.01, 0.01, fills=[fill("#FFFFFF")], shapes=[])
        self.objects[ROOT]["parentId"] = ROOT

    def add(self, sid, kind, name, x, y, w, h, parent=ROOT, rot=0, **kw):
        a = math.radians(rot)
        c, s = math.cos(a), math.sin(a)
        cx, cy = x + w / 2, y + h / 2

        def pt(px, py):
            dx, dy = px - cx, py - cy
            return dict(x=cx + c * dx - s * dy, y=cy + s * dx + c * dy)

        frame = parent
        while parent != ROOT and self.objects[frame]["type"] != "frame":
            frame = self.objects[frame]["parentId"]
        path = kind in ("path", "bool")
        o = dict(id=sid, name=name, type=kind, x=None if path else x, y=None if path else y,
                 width=None if path else w, height=None if path else h, rotation=rot,
                 selrect=dict(x=x, y=y, width=w, height=h, x1=x, y1=y, x2=x + w, y2=y + h),
                 points=[pt(x, y), pt(x + w, y), pt(x + w, y + h), pt(x, y + h)],
                 transform=dict(IDENT, a=c, b=s, c=-s, d=c),
                 transformInverse=dict(IDENT, a=c, b=-s, c=s, d=c),
                 parentId=parent, frameId=frame, flipX=None, flipY=None, pageId=self.id,
                 fills=[], strokes=[])
        o.update(kw)
        self.objects[sid] = o
        if sid != ROOT:
            self.objects[parent]["shapes"].append(sid)
        return sid

    def text(self, name, x, y, w, h, text, parent, size=14, weight=400, color="#212426",
             align="left", valign="top", grow="fixed", **kw):
        attrs = dict(fontId="gfont-work-sans", fontFamily="Work Sans", fontVariantId=str(weight),
                     fontSize=str(size), fontWeight=str(weight), fontStyle="normal",
                     lineHeight="1.3", letterSpacing="0", textTransform=kw.pop("transform", "none"),
                     textDecoration="none", fills=kw.pop("tfills", [fill(color)]))
        paragraphs = [dict(attrs, type="paragraph", textAlign=align,
                           children=[dict(attrs, text=line)]) for line in text.split("\n")]
        content = dict(type="root", verticalAlign=valign,
                       children=[dict(type="paragraph-set", children=paragraphs)])
        return self.add(uid(self.name + name), "text", name, x, y, w, h, parent,
                        growType=grow, content=content, **kw)


def png(w, h):
    rows = b"".join(b"\0" + b"".join(
        bytes((40 + 180 * x // w, 90 + 120 * y // h, 200 - 90 * x // w)) for x in range(w))
        for y in range(h))

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def star(cx, cy, r, inner=0.45, n=5):
    pts = [(cx + (r if i % 2 == 0 else r * inner) * math.sin(math.pi * i / n),
            cy - (r if i % 2 == 0 else r * inner) * math.cos(math.pi * i / n)) for i in range(2 * n)]
    return "M" + "L".join(f"{x:.3f},{y:.3f}" for x, y in pts) + "Z"


def build():
    p = Page(PAGE1, "Shapes", 0)
    b = p.add(uid("b1"), "frame", "Fills", 0, 0, 640, 440, shapes=[], fills=[fill("#FFFFFF")],
              r1=16, r2=16, r3=16, r4=16, showContent=False, shadow=[shadow("#000000", 0, 8, 24, opacity=.18)])
    p.text("Title", 32, 24, 400, 40, "Fills and gradients", b, 24, 600)
    p.add(uid("r1"), "rect", "Corner radii", 32, 88, 120, 88, b, fills=[fill("#6911D4")], r1=0, r2=32, r3=8, r4=48)
    p.add(uid("r2"), "rect", "Linear gradient", 176, 88, 120, 88, b, r1=8, r2=8, r3=8, r4=8,
          fills=[gradient("linear", [("#00D1B8", 1, 0), ("#0E9BE9", 1, 1)], 0, 0, 1, 1)])
    p.add(uid("c1"), "circle", "Radial gradient", 320, 88, 120, 88, b,
          fills=[gradient("radial", [("#FE9C07", 1, 0), ("#FF3277", 1, 1)], .5, .5, .5, 1, 1)])
    p.add(uid("i1"), "rect", "Image, cropped", 464, 88, 144, 88, b, r1=12, r2=12, r3=12, r4=12,
          fills=[dict(fillOpacity=1, fillImage=dict(id=MEDIA, width=160, height=120, mtype="image/png",
                                                    name="gradient", keepAspectRatio=True))])
    p.add(uid("r3"), "rect", "Rotated", 48, 220, 96, 64, b, 20, fills=[fill("#FF6FE0")], r1=8, r2=8, r3=8, r4=8,
          shadow=[shadow("#FF6FE0", 0, 10, 16, opacity=.5)])
    p.add(uid("p1"), "path", "Star", 186, 206, 100, 95, b, fills=[fill("#FE9C07")],
          content=star(236, 256, 50), shadow=[shadow("#3D2501", 0, 6, 12, 2, .35)])
    p.add(uid("r4"), "rect", "Inner shadow", 320, 212, 120, 80, b, fills=[fill("#E8EAEE")], r1=40, r2=40, r3=40, r4=40,
          shadow=[shadow("#18181A", 0, 6, 10, opacity=.45, style="inner-shadow")])
    p.add(uid("r5"), "rect", "Two fills", 464, 212, 144, 80, b, r1=12, r2=12, r3=12, r4=12,
          fills=[fill("#8C33EB", .4), fill("#FEDEAC")])
    g = p.add(uid("m1"), "group", "Mask", 32, 328, 120, 80, b, maskedGroup=True, shapes=[])
    p.add(uid("m1a"), "circle", "Mask shape", 32, 328, 120, 80, g, fills=[fill("#000000")])
    p.add(uid("m1b"), "rect", "Stripe", 20, 320, 70, 100, g, fills=[fill("#1345AA")])
    p.add(uid("m1c"), "rect", "Stripe", 90, 320, 80, 100, g, fills=[fill("#77E1F3")])
    p.add(uid("x1"), "rect", "Multiply bottom", 184, 332, 72, 72, b, fills=[fill("#0E9BE9")])
    p.add(uid("x2"), "circle", "Multiply top", 220, 332, 72, 72, b, fills=[fill("#FE9C07")], blendMode="multiply")
    p.add(uid("bl"), "circle", "Blurred", 340, 332, 72, 72, b, fills=[fill("#2D9F8F")],
          blur=dict(id=uid("blur"), type="layer-blur", value=6, hidden=False))
    og = p.add(uid("og"), "group", "Group 50 %", 472, 332, 120, 72, b, opacity=.5, shapes=[])
    p.add(uid("oga"), "rect", "A", 472, 332, 72, 72, og, fills=[fill("#18181A")])
    p.add(uid("ogb"), "rect", "B", 520, 332, 72, 72, og, fills=[fill("#FF3277")])

    b = p.add(uid("b2"), "frame", "Strokes", 700, 0, 440, 440, shapes=[], fills=[fill("#FFFFFF")], showContent=False)
    p.text("Title 2", 732, 24, 300, 40, "Strokes", b, 24, 600)
    for i, (al, col) in enumerate((("inner", "#C80857"), ("center", "#6911D4"), ("outer", "#1345AA"))):
        p.add(uid(f"s{i}"), "rect", f"Stroke {al}", 740 + i * 128, 96, 88, 64, b, fills=[fill("#EEF0F2")],
              strokes=[stroke(col, 8, al)], r1=8, r2=8, r3=8, r4=8)
    for i, st in enumerate(("dashed", "dotted", "mixed")):
        p.add(uid(f"d{i}"), "rect", f"Stroke {st}", 740 + i * 128, 200, 88, 64, b, strokes=[stroke("#18181A", 3, "center", st)])
    p.add(uid("op"), "path", "Open path", 740, 300, 344, 60, b,
          strokes=[stroke("#00D1B8", 6, "inner", strokeCapStart="round", strokeCapEnd="round")],
          content=[dict(command="move-to", params=dict(x=740, y=360)),
                   dict(command="curve-to", params=dict(c1x=820, c1y=240, c2x=900, c2y=420, x=1084, y=300))])
    p.text("Stroke text", 732, 372, 360, 48, "Stroke on text", b, 34, 700, "#FFFFFF",
           strokes=[stroke("#FF3277", 2, "outer")])

    b = p.add(uid("b3"), "frame", "Text", 0, 500, 640, 260, shapes=[], fills=[fill("#18181A")], showContent=False)
    p.text("Left", 32, 532, 180, 90, "Left aligned, with automatic wrapping in a fixed width.", b, 14, 400, "#FFFFFF")
    p.text("Center", 230, 532, 180, 90, "Centered\ntwo paragraphs", b, 14, 500, "#7EFFF5", "center", "center")
    p.text("Right", 428, 532, 180, 90, "Right\nbottom", b, 14, 700, "#BB97D8", "right", "bottom")
    p.text("Gradient", 32, 650, 560, 70, "Gradient text", b, 52, 700, transform="uppercase",
           tfills=[gradient("linear", [("#7EFFF5", 1, 0), ("#FF6FE0", 1, 1)], 0, 0, 1, 0)])

    b = p.add(uid("b4"), "frame", "Nested", 700, 500, 440, 260, shapes=[], fills=[fill("#E1D2F5")], showContent=False)
    f = p.add(uid("b5"), "frame", "Rotated board", 780, 550, 200, 140, b, -12, shapes=[], fills=[fill("#FFFFFF")],
              showContent=False, r1=20, r2=20, r3=20, r4=20, strokes=[stroke("#6911D4", 4, "inner")])
    p.add(uid("b5a"), "circle", "Sticks out", 920, 480, 120, 120, f, fills=[fill("#A977D1")])
    p.add(uid("sv"), "svg-raw", "Embedded SVG", 1040, 700, 40, 40, b, content=dict(tag="svg", attrs={}, content=[]))

    q = Page(PAGE2, "Second page", 1)
    b = q.add(uid("q1"), "frame", "Empty board", 0, 0, 390, 844, shapes=[], fills=[fill("#FFFFFF")])

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    img = png(160, 120)
    with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as z:
        def w(path, data):
            z.writestr(zipfile.ZipInfo(path, (2026, 1, 1, 0, 0, 0)), json.dumps(data, indent=2, ensure_ascii=False),
                       zipfile.ZIP_DEFLATED)
        features = ["layout/grid", "components/v2", "fdata/shape-data-type"]
        w("manifest.json", dict(type="penpot/export-files", version=1, generatedBy="punktir/demo",
                                files=[dict(id=FILE, name="Demo", features=features)], relations=[]))
        w(f"files/{FILE}.json", dict(id=FILE, name="Demo", features=features, revn=1, vern=0, version=67,
                                     isShared=False, options=dict(componentsV2=True)))
        for page in (p, q):
            meta = dict(id=page.id, name=page.name, index=page.index, options={})
            if page is p:
                meta["background"] = "#E8E9EA"
            w(f"files/{FILE}/pages/{page.id}.json", meta)
            for sid, o in page.objects.items():
                w(f"files/{FILE}/pages/{page.id}/{sid}.json", o)
        w(f"files/{FILE}/media/{MEDIA}.json", dict(id=MEDIA, name="gradient", width=160, height=120,
                                                   mtype="image/png", mediaId=OBJ, isLocal=True))
        w(f"objects/{OBJ}.json", dict(id=OBJ, size=len(img), contentType="image/png", bucket="file-media-object"))
        z.writestr(zipfile.ZipInfo(f"objects/{OBJ}.png"), img, zipfile.ZIP_STORED)
    print(OUT, len(p.objects) + len(q.objects), "shapes")


if __name__ == "__main__":
    build()
