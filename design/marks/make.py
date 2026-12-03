#!/usr/bin/env python3
"""The mark, written for every app: app icons, the menu bar and the tray.

    python3 design/marks/make.py

The drawings are research/design-system-2026-12/v2/marks/make.py's, kept line
for line: the app icon is designed on a 1024 canvas with a module of 36 and
drawn again on its own pixel grid at every size up to 200 px; the menu bar
and tray pictures are drawn on their own pixel grids, one per state (ready,
listening, writing, needs), never animated. Colours come from
design/tokens.json. Writes

  Mac      Assets.xcassets/AppIcon.appiconset   16 to 512 pt, 1x and 2x; the build
                                                makes AppIcon.icns of it
           Assets.xcassets/Marks/               menubar-<state>, a template at 18 by
                                                16 pt; menubar-<state>-colour for
                                                listening, writing and needs
  iPhone   Assets.xcassets/AppIcon.appiconset   default, dark and tinted
  desktop  src-tauri/icons/icon.png, icon.ico,  the mark on its warm white tile,
           tray.png                             which a dark taskbar needs
           src-tauri/icons/tray/                <state>-<px>-<light|dark>.png at 16,
                                                20, 24 and 32 px

Needs Pillow and rsvg-convert (librsvg).
"""
import io, json, math, pathlib, shutil, subprocess
from PIL import Image, ImageDraw

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
COLOUR = json.loads((ROOT / "design/tokens.json").read_text())["colour"]
PAGE, INK = COLOUR["page"]["light"], COLOUR["ink"]["light"]
RED, BLUE, YEL = (COLOUR[k]["light"] for k in ("red", "blue", "yellow"))
DRED, DBLUE, DYEL = (COLOUR[k]["dark"] for k in ("red", "blue", "yellow"))


def f(v):
    s = f"{v:.2f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s


# ---------------------------------------------------------------- shapes as path data
def squircle(x, y, w, h, R, xi=0.6):
    """Apple's continuous corner, the outline of an app icon in 2026: radius R (22.37% of the side), smoothing xi."""
    p = min((1 + xi) * R, min(w, h) / 2)
    am = 90 * (1 - xi)
    arc = math.sin(math.radians(am / 2)) * R * math.sqrt(2)
    alpha = (90 - am) / 2
    p34 = R * math.tan(math.radians(alpha / 2))
    beta = 45 * xi
    c = p34 * math.cos(math.radians(beta))
    d = c * math.tan(math.radians(beta))
    b = (p - arc - c - d) / 3
    a = 2 * b
    F = f
    return (f"M{F(x + w - p)} {F(y)}"
            f"c{F(a)} 0 {F(a + b)} 0 {F(a + b + c)} {F(d)}a{F(R)} {F(R)} 0 0 1 {F(arc)} {F(arc)}c{F(d)} {F(c)} {F(d)} {F(b + c)} {F(d)} {F(a + b + c)}"
            f"L{F(x + w)} {F(y + h - p)}"
            f"c0 {F(a)} 0 {F(a + b)} {F(-d)} {F(a + b + c)}a{F(R)} {F(R)} 0 0 1 {F(-arc)} {F(arc)}c{F(-c)} {F(d)} {F(-(b + c))} {F(d)} {F(-(a + b + c))} {F(d)}"
            f"L{F(x + p)} {F(y + h)}"
            f"c{F(-a)} 0 {F(-(a + b))} 0 {F(-(a + b + c))} {F(-d)}a{F(R)} {F(R)} 0 0 1 {F(-arc)} {F(-arc)}c{F(-d)} {F(-c)} {F(-d)} {F(-(b + c))} {F(-d)} {F(-(a + b + c))}"
            f"L{F(x)} {F(y + p)}"
            f"c0 {F(-a)} 0 {F(-(a + b))} {F(d)} {F(-(a + b + c))}a{F(R)} {F(R)} 0 0 1 {F(arc)} {F(-arc)}c{F(c)} {F(-d)} {F(b + c)} {F(-d)} {F(a + b + c)} {F(-d)}Z")


def rrect(x0, y0, x1, y1, r=0, top_only=False):
    r = max(0, min(r, (x1 - x0) / 2, (y1 - y0) / 2))
    if r < 0.05:
        return f"M{f(x0)} {f(y0)}H{f(x1)}V{f(y1)}H{f(x0)}Z"
    if top_only:
        return (f"M{f(x0)} {f(y1)}V{f(y0 + r)}A{f(r)} {f(r)} 0 0 1 {f(x0 + r)} {f(y0)}H{f(x1 - r)}"
                f"A{f(r)} {f(r)} 0 0 1 {f(x1)} {f(y0 + r)}V{f(y1)}Z")
    return (f"M{f(x0 + r)} {f(y0)}H{f(x1 - r)}A{f(r)} {f(r)} 0 0 1 {f(x1)} {f(y0 + r)}V{f(y1 - r)}"
            f"A{f(r)} {f(r)} 0 0 1 {f(x1 - r)} {f(y1)}H{f(x0 + r)}A{f(r)} {f(r)} 0 0 1 {f(x0)} {f(y1 - r)}"
            f"V{f(y0 + r)}A{f(r)} {f(r)} 0 0 1 {f(x0 + r)} {f(y0)}Z")


def circle(cx, cy, r):
    return f"M{f(cx - r)} {f(cy)}a{f(r)} {f(r)} 0 1 0 {f(2 * r)} 0a{f(r)} {f(r)} 0 1 0 {f(-2 * r)} 0Z"


def _corners(pts, r):
    """For each corner of a convex polygon: the two tangent points and the radius actually used."""
    n, out = len(pts), []
    for i in range(n):
        p0, p1, p2 = pts[i - 1], pts[i], pts[(i + 1) % n]
        u = (p0[0] - p1[0], p0[1] - p1[1]); lu = math.hypot(*u); u = (u[0] / lu, u[1] / lu)
        v = (p2[0] - p1[0], p2[1] - p1[1]); lv = math.hypot(*v); v = (v[0] / lv, v[1] / lv)
        th = math.acos(max(-1, min(1, u[0] * v[0] + u[1] * v[1])))
        t = min(r / math.tan(th / 2), lu / 2, lv / 2)
        rr = t * math.tan(th / 2)
        a = (p1[0] + u[0] * t, p1[1] + u[1] * t); b = (p1[0] + v[0] * t, p1[1] + v[1] * t)
        cross = u[0] * v[1] - u[1] * v[0]
        out.append((a, b, rr, 0 if cross > 0 else 1, p1, th))
    return out


def rpoly(pts, r):
    """A convex polygon with every corner rounded by r."""
    cs = _corners(pts, r)
    d = f"M{f(cs[0][0][0])} {f(cs[0][0][1])}"
    for i, (a, b, rr, sw, _, _) in enumerate(cs):
        if i:
            d += f"L{f(a[0])} {f(a[1])}"
        d += f"A{f(rr)} {f(rr)} 0 0 {sw} {f(b[0])} {f(b[1])}" if rr > 0.05 else f"L{f(b[0])} {f(b[1])}"
    return d + "Z"


def rpoly_pts(pts, r, steps=12):
    """The same rounded polygon as points, for the pixel renderer."""
    out = []
    for a, b, rr, sw, p, th in _corners(pts, r):
        if rr < 0.05:
            out.append(p); continue
        bis = ((a[0] + b[0]) / 2 - p[0], (a[1] + b[1]) / 2 - p[1]); lb = math.hypot(*bis)
        dist = rr / math.sin(th / 2)
        c = (p[0] + bis[0] / lb * dist, p[1] + bis[1] / lb * dist)
        a0 = math.atan2(a[1] - c[1], a[0] - c[0]); a1 = math.atan2(b[1] - c[1], b[0] - c[0])
        da = (a1 - a0 + math.pi) % (2 * math.pi) - math.pi
        for k in range(steps + 1):
            t = a0 + da * k / steps
            out.append((c[0] + rr * math.cos(t), c[1] + rr * math.sin(t)))
    return out


def inset(pts, d):
    """A triangle moved in by d on every side (the yellow inside its ink edge)."""
    n, lines = len(pts), []
    sg = 1 if sum(pts[i][0] * pts[(i + 1) % n][1] - pts[(i + 1) % n][0] * pts[i][1] for i in range(n)) > 0 else -1
    for i in range(n):
        a, b = pts[i], pts[(i + 1) % n]; dx, dy = b[0] - a[0], b[1] - a[1]; L = math.hypot(dx, dy)
        nx, ny = (-dy / L, dx / L) if sg > 0 else (dy / L, -dx / L)
        lines.append(((a[0] + nx * d, a[1] + ny * d), (dx, dy)))
    out = []
    for i in range(n):
        (p1, d1), (p2, d2) = lines[i - 1], lines[i]
        den = d1[0] * d2[1] - d1[1] * d2[0]
        t = ((p2[0] - p1[0]) * d2[1] - (p2[1] - p1[1]) * d2[0]) / den
        out.append((p1[0] + d1[0] * t, p1[1] + d1[1] * t))
    return out


def edge_dist(p, a, b):
    """Distance from point p to the line through a and b."""
    return abs((b[0] - a[0]) * (a[1] - p[1]) - (a[0] - p[0]) * (b[1] - a[1])) / math.hypot(b[0] - a[0], b[1] - a[1])


# ---------------------------------------------------------------- the app icon
class T:
    """Where the 1024 design canvas lands: tile origin (ox, oy) and size S in output units. snap = draw on whole pixels."""
    def __init__(self, ox, oy, S, snap=False):
        self.ox, self.oy, self.S, self.snap = ox, oy, S, snap
        self.k = S / 1024

    def X(self, u): return self.ox + u * self.k
    def Y(self, u): return self.oy + u * self.k


def boost(tile_px):
    """Optical size: below about 72 px the mark grows inside its tile, as small type is drawn wider."""
    return 1 + 0.18 * max(0.0, min(1.0, (72 - tile_px) / 46))


# The triangle, in modules of 36 on the 1024 canvas. Equilateral, base 19 modules, points softened by one module.
# Three columns 2.5 modules wide and 0.75 apart rise from the triangle's own ground line: short, tall, medium.
# In the mark the tall column runs out through the point and stands RISE modules above it (3 of 24 units), so the
# outline is no warning sign. The short and medium columns are 4 and 6 modules: 6 is the tallest the medium can be
# while keeping 1.25 modules of wall beside its top.
MOD = 36
TRI = dict(base=7.5, W=19, rc=1.0, colw=2.5, gap=0.75, hs=(4, 9, 6), colr=0.3, wall=1.25, closed_lift=2, closed_hs=(3, 7, 5))
RISE = 2.0
TOP_SHARE = 0.38       # of the tile's spare height, the part above the column (the rest below the ground line)
MARK_BOOST = 0.65      # the mark grows at small sizes only this much of the full boost: its column needs the headroom


def tri_geom(t, closed=False, through=False):
    g = TRI
    b = (boost(t.S) if not through else 1 + (boost(t.S) - 1) * MARK_BOOST) if t.snap else 1.0
    k = t.k * b * MOD                                   # output units per module
    cx, cy = t.X(512), t.Y(512)
    base = g["base"]
    if through:                                         # grown at small sizes, the margins keep their ratio
        half, tall = 512 / MOD, (g["W"] * math.sqrt(3) / 2 + RISE) * b
        base = (-half + TOP_SHARE * (2 * half - tall) + tall) / b
    yb = cy + base * k
    w, gp = g["colw"] * k, g["gap"] * k
    lift = g["closed_lift"] * k if closed else 0
    hs = [h * k for h in (g["closed_hs"] if closed else g["hs"])]
    minwall = g["wall"] * k
    if t.snap:
        w = max(1, round(w)); gp = max(1, round(gp)); lift = round(lift)
        tot = 3 * w + 2 * gp
        left = round(cx - tot / 2); cx = left + tot / 2
        yb = round(yb)
        hs = [max(1, round(h)) for h in hs]
        minwall = max(0.9, minwall)
    left = cx - (3 * w + 2 * gp) / 2
    W = g["W"] * k; H = W * math.sqrt(3) / 2
    apex, bl, br = (cx, yb - H), (cx - W / 2, yb), (cx + W / 2, yb)
    bottom = yb - lift
    cols = []
    for i, h in enumerate(hs):
        x0 = left + i * (w + gp); x1 = x0 + w
        if through and i == 1:                          # out through the point
            top = apex[1] - RISE * k
            if t.snap: top = math.floor(top)
            cols.append([x0, x1, bottom - top]); continue
        while h > 1 and min(edge_dist((x0, bottom - h), apex, bl), edge_dist((x1, bottom - h), apex, br)) < minwall:
            h -= 1 if t.snap else 0.5                   # keep a wall beside the top of every column
        cols.append([x0, x1, h])
    if t.snap and not through:                          # keep short < medium < tall where the pixels allow it
        if cols[2][2] >= cols[1][2]: cols[2][2] = max(1, cols[1][2] - 1)
    if t.snap and cols[0][2] >= cols[2][2] and cols[2][2] > 1: cols[0][2] = max(1, cols[2][2] - 1)
    cr = g["colr"] * k if (not t.snap or g["colr"] * k >= 0.6) else 0
    rc = max(g["rc"] * k, 0.8 if t.snap else 0)
    return dict(apex=apex, bl=bl, br=br, rc=rc, bottom=bottom, cols=cols, cr=cr, w=w, gp=gp, k=k, closed=closed)


def art_triangle(t, look, closed=False, stacked=False, through=False):
    G = tri_geom(t, closed, through)
    tri = rpoly([G["apex"], G["br"], G["bl"]], G["rc"])
    cols = []
    for x0, x1, h in G["cols"]:
        if stacked:   # the same columns as stacked squares, a quarter module apart
            s, gq = G["w"], G["k"] * 0.5
            n = max(1, round((h + gq) / (s + gq)))
            for j in range(n):
                y1 = G["bottom"] - j * (s + gq)
                cols.append(rrect(x0, y1 - s, x1, y1, G["cr"]))
        else:
            cols.append(rrect(x0, G["bottom"] - h, x1, G["bottom"], G["cr"], top_only=not closed))
    cols = "".join(cols)
    if look == "mono":   # Apple's rule for the mono layer: the most recognisable part white, the rest grey
        return [("lo", tri, None), ("hi", cols, None)]
    return [("ink", tri, None), ("red", cols, None)]


def art_mark(t, look): return art_triangle(t, look, through=True)

# ---------------------------------------------------------------- the app icon's appearances
# default and dark are drawn; tinted is the mono layer (the columns white, the triangle grey) on black, which the
# system tints as it does every icon
LOOKS = {
    "default": dict(tile=PAGE, art="full", map={"ink": INK, "red": RED}),
    "dark":    dict(tile=INK, art="full", map={"ink": PAGE, "red": DRED}),
    "tinted":  dict(tile="#000000", art="mono", map={"hi": "#FFFFFF", "lo": "#575757"}),
}

def icon(px, look="default", mac=False):
    """The app icon as SVG. px = drawn size. Large sizes are exact vectors; 200 px and under are snapped to pixels.
    mac = the macOS tile: 824 of the 1024 canvas, the artwork filling the tile."""
    snap = px <= 200
    N = px if snap else 1024
    L = LOOKS[look]
    if mac:
        tile = N * 824 / 1024
        if snap:
            tile = round(tile); tile += (N - tile) % 2
        m = (N - tile) / 2
    else:
        tile, m = N, 0
    t = T(m, m, tile, snap)
    sq = squircle(m, m, tile, tile, 0.2237 * tile)
    parts = [f'<path d="{sq}" fill="{L["tile"]}"/>']
    for role, d, rule in art_mark(t, "mono" if L["art"] == "mono" else "full"):
        fr = f' fill-rule="{rule}"' if rule else ""
        parts.append(f'<path d="{d}" fill="{L["map"][role]}"{fr}/>')
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {f(N)} {f(N)}" width="{px}" height="{px}">{"".join(parts)}</svg>'


# ---------------------------------------------------------------- menu bar and tray: one picture per state
# Each size is its own drawing on its own pixel grid: every edge that can sit on a whole pixel does, only the
# triangle's slopes are smoothed. Mac numbers are points (the 2x file draws the same numbers twice as fine);
# Windows and GNOME numbers are pixels. At rest: the mark in one colour. The family's own signs say the rest:
# listening the five columns, writing the three dots lying down, needs you the yellow warning sign on its ink edge.
#   mark: apex, half the base, ground, the columns as (left, right, top); the middle one runs out through the point.
#         At 16 tall only the tall column stays: the short and medium ones fill in (16 pixels is its own drawing).
#   sky: left edge, column width, gap, heights. dots: left edge, size, gap, top. need: apex, half base, ground, edge, the !
GLYPHS = {
    "mac": dict(box=(18, 16),
                mark=dict(apex=(9, 2), half=8, ground=16, cols=((8, 10, 0),)),
                sky=dict(x=0, w=2, gap=2, hs=(8, 16, 11, 13, 5), ground=16),
                dots=dict(x=0, d=4, gap=3, y=12),
                need=dict(apex=(9, 0.5), half=9, ground=16, edge=1, bar=(8, 5, 10, 10), dot=(8, 11, 10, 13))),
    "16": dict(box=(16, 16),
               mark=dict(apex=(8, 2), half=7, ground=15, cols=((7, 9, 0),)),
               sky=dict(x=1, w=2, gap=1, hs=(7, 15, 10, 12, 5), ground=15),
               dots=dict(x=0, d=4, gap=2, y=11),
               need=dict(apex=(8, 1), half=8, ground=15, edge=1, bar=(7, 5, 9, 10), dot=(7, 11, 9, 13))),
    "20": dict(box=(20, 20),
               mark=dict(apex=(10, 3), half=10, ground=19, cols=((6, 8, 16), (9, 11, 0), (12, 14, 14))),
               sky=dict(x=1, w=2, gap=2, hs=(9, 19, 13, 16, 6), ground=19),
               dots=dict(x=1, d=4, gap=3, y=15),
               need=dict(apex=(10, 1.5), half=10, ground=19, edge=1, bar=(9, 7, 11, 13), dot=(9, 14, 11, 16))),
    "24": dict(box=(24, 24),
               mark=dict(apex=(12, 3), half=12, ground=23, cols=((8, 10, 17), (11, 13, 0), (14, 16, 14))),
               sky=dict(x=0, w=3, gap=2, hs=(12, 23, 15, 19, 8), ground=23),
               dots=dict(x=0, d=6, gap=3, y=17),
               need=dict(apex=(12, 2), half=12, ground=23, edge=1.5, floor=2, bar=(11, 8, 13, 15), dot=(11, 17, 13, 19))),
}
STATES = (("ready", "ready"), ("listening", "listening"), ("writing", "writing"), ("needs", "needs you"))


def glyph_ops(kind, state, coloured):
    """The drawing as layers: (shape, geometry, role). A later layer covers the ones before it; 'cut' clears."""
    g = GLYPHS[kind]
    if state == "ready":
        m = g["mark"]; (ax, ay), hw, gr = m["apex"], m["half"], m["ground"]
        ops = [("poly", rpoly_pts([(ax, ay), (ax + hw, gr), (ax - hw, gr)], 0.75), "fg")]
        for x0, x1, top in m["cols"]:
            ops.append(("rect", (x0 - 1, -1 if top == 0 else top - 1, x1 + 1, gr + 1), "cut"))
        for x0, x1, top in m["cols"]:
            ops.append(("rect", (x0, top, x1, gr), "fg"))
        return ops
    if state == "listening":
        s = g["sky"]
        return [("rect", (s["x"] + i * (s["w"] + s["gap"]), s["ground"] - h, s["x"] + i * (s["w"] + s["gap"]) + s["w"], s["ground"]),
                 "red" if coloured else "fg") for i, h in enumerate(s["hs"])]
    if state == "writing":
        s = g["dots"]
        return [("ell", (s["x"] + i * (s["d"] + s["gap"]), s["y"], s["x"] + i * (s["d"] + s["gap"]) + s["d"], s["y"] + s["d"]),
                 "blue" if coloured else "fg") for i in range(3)]
    n = g["need"]; (ax, ay), hw, gr = n["apex"], n["half"], n["ground"]
    tri = [(ax, ay), (ax + hw, gr), (ax - hw, gr)]
    if not coloured:
        return [("poly", rpoly_pts(tri, 1.0), "fg"), ("rect", n["bar"], "cut"), ("rect", n["dot"], "cut")]
    inner = inset(tri, n["edge"])
    if "floor" in n:                                    # the yellow stops on a whole pixel above the ground
        a_, b_, c_ = inner; fl = gr - n["floor"]
        inner = [a_, (a_[0] + (b_[0] - a_[0]) * (fl - a_[1]) / (b_[1] - a_[1]), fl), (a_[0] + (c_[0] - a_[0]) * (fl - a_[1]) / (c_[1] - a_[1]), fl)]
    return [("poly", rpoly_pts(tri, 1.0), "edge"), ("poly", rpoly_pts(inner, 0.5), "yellow"),
            ("rect", n["bar"], "edge"), ("rect", n["dot"], "edge")]


def raster(kind, state, palette, coloured, scale=1, ss=16):
    """True pixels on a transparent ground: drawn 16 times finer, then box-filtered down like a rasteriser."""
    Wb, Hb = GLYPHS[kind]["box"]
    S = scale * ss
    im = Image.new("RGBA", (Wb * S, Hb * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    for shape, geo, role in glyph_ops(kind, state, coloured):
        c = (0, 0, 0, 0) if role == "cut" else palette[role]
        if shape == "poly":
            d.polygon([(x * S, y * S) for x, y in geo], fill=c)
        elif shape == "rect":
            a, b, cc, e = geo; d.rectangle([a * S, b * S, cc * S - 1, e * S - 1], fill=c)
        else:
            a, b, cc, e = geo; d.ellipse([a * S, b * S, cc * S - 1, e * S - 1], fill=c)
    return im.resize((Wb * scale, Hb * scale), Image.BOX)


# the one colour drawing on each bar: macOS 26 menu bar over a light and a dark desktop, the Windows 11 taskbar,
# the GNOME top bar
TEMPLATE = {"mac light": INK, "mac dark": PAGE, "win light": INK, "win dark": PAGE, "gnome": "#FFFFFF"}


def glyph(kind, state, bar, coloured, scale):
    light = bar in ("mac light", "win light")
    pal = {"fg": TEMPLATE[bar], "red": RED if light else DRED, "blue": BLUE if light else DBLUE,
           "yellow": YEL if light else DYEL, "edge": INK}
    return raster(kind, state, pal, coloured and state != "ready", scale)


# ================================================================ outputs
STATE_NAMES = [state for state, _ in STATES]
MAC_ICON = ROOT / "apps/macos/OpenRamble/Assets.xcassets/AppIcon.appiconset"
MAC_MARKS = ROOT / "apps/macos/OpenRamble/Assets.xcassets/Marks"
IOS_ICON = ROOT / "apps/ios/OpenRamble/Assets.xcassets/AppIcon.appiconset"
DESKTOP = ROOT / "apps/desktop/src-tauri/icons"
INFO = {"author": "xcode", "version": 1}


def app_icon(px, look="default", mac=False):
    """the icon drawn at px pixels"""
    out = subprocess.run(["rsvg-convert", "-w", str(px), "-h", str(px)], input=icon(px, look, mac).encode(),
                         capture_output=True, check=True).stdout
    return Image.open(io.BytesIO(out)).convert("RGBA")


def opaque(img, colour):
    base = Image.new("RGBA", img.size, colour)
    base.alpha_composite(img)
    return base.convert("RGB")


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2) + "\n")


def write_mac_icon():
    """In an asset catalog, not as a bare .icns: macOS 26 and later take a bare .icns for a legacy icon and, under
    the dark icon style, swap its warm white tile for black, which the ink triangle then disappears into. An
    icon from the asset catalog is shown as drawn."""
    shutil.rmtree(MAC_ICON, ignore_errors=True)
    MAC_ICON.mkdir(parents=True)
    images = []
    for pt in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            filename = f"AppIcon-{pt}@{scale}x.png"
            app_icon(pt * scale, mac=True).save(MAC_ICON / filename)
            images.append({"filename": filename, "idiom": "mac", "scale": f"{scale}x", "size": f"{pt}x{pt}"})
    write_json(MAC_ICON / "Contents.json", {"images": images, "info": INFO})


def write_menu_bar():
    """a template per state, and the coloured states for a light and a dark menu bar"""
    shutil.rmtree(MAC_MARKS, ignore_errors=True)
    MAC_MARKS.mkdir(parents=True)
    write_json(MAC_MARKS / "Contents.json", {"info": INFO})
    def imageset(name, state, looks, template):
        out = MAC_MARKS / f"{name}.imageset"
        out.mkdir()
        images = []
        for look, bar, coloured in looks:
            for scale in (1, 2):
                filename = f"{name}{'-dark' if look == 'dark' else ''}@{scale}x.png"
                glyph("mac", state, bar, coloured, scale).save(out / filename)
                entry = {"filename": filename, "idiom": "universal", "scale": f"{scale}x"}
                if look == "dark":
                    entry = {"appearances": [{"appearance": "luminosity", "value": "dark"}], **entry}
                images.append(entry)
        write_json(out / "Contents.json", {"images": images, "info": INFO,
                                           "properties": {"template-rendering-intent": "template" if template else "original"}})
    for state in STATE_NAMES:
        imageset(f"menubar-{state}", state, [("light", "mac light", False)], True)
        if state != "ready":
            imageset(f"menubar-{state}-colour", state, [("light", "mac light", True), ("dark", "mac dark", True)], False)


def write_iphone_icon():
    for old in IOS_ICON.glob("*.png"):
        old.unlink()
    opaque(app_icon(1024), PAGE).save(IOS_ICON / "AppIcon.png")
    opaque(app_icon(1024, "dark"), INK).save(IOS_ICON / "AppIcon-dark.png")
    opaque(app_icon(1024, "tinted"), "#000000").convert("L").save(IOS_ICON / "AppIcon-tinted.png")
    entry = {"idiom": "universal", "platform": "ios", "size": "1024x1024"}
    write_json(IOS_ICON / "Contents.json", {"images": [
        {"filename": "AppIcon.png", **entry},
        {"appearances": [{"appearance": "luminosity", "value": "dark"}], "filename": "AppIcon-dark.png", **entry},
        {"appearances": [{"appearance": "luminosity", "value": "tinted"}], "filename": "AppIcon-tinted.png", **entry},
    ], "info": INFO})


def write_desktop():
    """Windows and Linux keep the warm white tile behind the triangle: an ink mark alone vanishes on a dark taskbar."""
    app_icon(512).save(DESKTOP / "icon.png")
    sizes = (16, 20, 24, 32, 40, 48, 64, 128, 256)
    drawn = [app_icon(px) for px in sizes]
    drawn[-1].save(DESKTOP / "icon.ico", sizes=[(px, px) for px in sizes], append_images=drawn[:-1])
    app_icon(32).save(DESKTOP / "tray.png")
    tray = DESKTOP / "tray"
    shutil.rmtree(tray, ignore_errors=True)
    tray.mkdir()
    for state in STATE_NAMES:
        for px in (16, 20, 24, 32):                 # no drawing of its own at 32: the 16 one, twice as fine
            kind, scale = ("16", 2) if px == 32 else (str(px), 1)
            for bar in ("light", "dark"):
                glyph(kind, state, f"win {bar}", True, scale).save(tray / f"{state}-{px}-{bar}.png")


if __name__ == "__main__":
    write_mac_icon()
    write_menu_bar()
    write_iphone_icon()
    write_desktop()
    print("wrote the Mac, iPhone and desktop icons, the menu bar and the tray pictures")
