#!/usr/bin/env python3
"""The mark, written for every app: app icons, the menu bar and the tray.

    python3 design/marks/make.py

The drawings are research/design-system-2026-12/v2/marks/make.py's, kept line
for line. The mark is a disc: its left half your voice in red, its right half
three ink lines, what you said written. The app icon is designed on a 1024
canvas with a module of 32 and drawn again on its own pixel grid at every size
up to 200 px; the menu bar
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
           ui/index.html                        the mark at the top of the window, 28
                                                px, drawn on whole pixels in place

Needs Pillow and rsvg-convert (librsvg).
"""
import io, json, math, pathlib, re, shutil, subprocess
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


def rpoly_pts(pts, r, steps=12):
    """A convex polygon with every corner rounded by r, as points for the pixel renderer."""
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


# ---------------------------------------------------------------- the disc, cut: exact arcs
def _arc(r, p, sweep):
    return f"A{f(r)} {f(r)} 0 0 {sweep} {f(p[0])} {f(p[1])}" if r > 0 else f"L{f(p[0])} {f(p[1])}"


def voice_half(cx, cy, R, a, p=0):
    """The part of a disc left of the line x = a (a at or left of the centre), its two corners rounded by p."""
    dx = a - p - cx
    dy = math.sqrt(max(0.0, (R - p) ** 2 - dx * dx))
    q = R / (R - p)
    ct, cb = (cx + dx * q, cy - dy * q), (cx + dx * q, cy + dy * q)
    return f"M{f(a)} {f(cy + dy)}V{f(cy - dy)}" + _arc(p, ct, 0) + _arc(R, cb, 0) + _arc(p, (a, cy + dy), 0) + "Z"


def line_slice(cx, cy, R, a, y0, y1, p=0):
    """The part of a disc right of x = a and between y0 and y1: flat on the left, top and bottom, the circle on the
    right, every corner rounded by p."""
    s = math.sqrt(max(0.0, R * R - (a - cx) ** 2))
    q = R / (R - p)
    on = lambda x, y: (cx + (x - cx) * q, cy + (y - cy) * q)      # from a corner's centre out to the circle
    if y0 <= cy - s:                                               # the cut meets the circle: no top edge
        yc = cy - math.sqrt(max(0.0, (R - p) ** 2 - (a + p - cx) ** 2))
        d = f"M{f(a)} {f(yc)}" + _arc(p, on(a + p, yc), 1)
    else:
        xc = cx + math.sqrt(max(0.0, (R - p) ** 2 - (y0 + p - cy) ** 2))
        d = f"M{f(a)} {f(y0 + p)}" + _arc(p, (a + p, y0), 1) + f"H{f(xc)}" + _arc(p, on(xc, y0 + p), 1)
    if y1 >= cy + s:
        yc = cy + math.sqrt(max(0.0, (R - p) ** 2 - (a + p - cx) ** 2))
        return d + _arc(R, on(a + p, yc), 1) + _arc(p, (a, yc), 1) + "Z"
    xc = cx + math.sqrt(max(0.0, (R - p) ** 2 - (y1 - p - cy) ** 2))
    return d + _arc(R, on(xc, y1 - p), 1) + _arc(p, (xc, y1), 1) + f"H{f(a + p)}" + _arc(p, (a, y1 - p), 1) + "Z"


def disc_pts(cx, cy, R, x0, x1, y0, y1, steps=256):
    """The disc inside the box x0..x1, y0..y1, as points for the pixel renderer."""
    pts = [(cx + R * math.cos(2 * math.pi * k / steps), cy + R * math.sin(2 * math.pi * k / steps)) for k in range(steps)]
    def clip(poly, inside, cut):
        out = []
        for i in range(len(poly)):
            p, q = poly[i - 1], poly[i]
            if inside(q):
                if not inside(p): out.append(cut(p, q))
                out.append(q)
            elif inside(p):
                out.append(cut(p, q))
        return out
    xcut = lambda v: (lambda p, q: (v, p[1] + (q[1] - p[1]) * (v - p[0]) / (q[0] - p[0])))
    ycut = lambda v: (lambda p, q: (p[0] + (q[0] - p[0]) * (v - p[1]) / (q[1] - p[1]), v))
    for inside, cut in ((lambda p: p[0] >= x0, xcut(x0)), (lambda p: p[0] <= x1, xcut(x1)),
                        (lambda p: p[1] >= y0, ycut(y0)), (lambda p: p[1] <= y1, ycut(y1))):
        pts = clip(pts, inside, cut)
    return pts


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


# The mark: a disc, said and written. On the 1024 canvas, module 32: a disc 19 modules across (608), cut down the
# middle by a gap of 1.25 modules (40). The left half is your voice, red. The right half is cut by two more gaps of
# the same 40 into three lines 5.5 modules tall (176), ink: what you said, written. Every corner is rounded by 0.375
# module (12), as the toy's blocks are. Drawn again at every size up to 200 px: each gap a whole pixel, at least one;
# the pixels left over go to the top and bottom lines, which lose the most to the curve (an odd one to the middle).
DISC = dict(R=304, gap=40, lines=3, round=12)


def line_heights(D, g, n):
    """The lines of a disc D pixels across, cut by gaps of g: the pixels left over go to the top and bottom lines,
    an odd one to the middle."""
    h, extra = divmod(D - (n - 1) * g, n)
    hs = [h] * n
    if extra == 1: hs[n // 2] += 1
    elif extra == 2: hs[0] += 1; hs[-1] += 1
    return hs


def disc_geom(t):
    b = boost(t.S) if t.snap else 1.0
    k = t.k * b
    R, g, p = DISC["R"] * k, DISC["gap"] * k, DISC["round"] * k
    cx, cy, n = t.X(512), t.Y(512), DISC["lines"]
    if t.snap:
        g = max(1, round(g)); D = round(2 * R); R = D / 2
        top = round(cy - R); cy = top + R
        a0 = round(cx - g / 2); cx = a0 + g / 2
        hs = line_heights(D, g, n)
        if p < 0.5: p = 0
    else:
        top = cy - R
        hs = [(2 * R - (n - 1) * g) / n] * n
    bands, y = [], top
    for h in hs:
        bands.append((y, y + h)); y += h + g
    return dict(cx=cx, cy=cy, R=R, a0=cx - g / 2, a1=cx + g / 2, bands=bands, p=p)


def art_mark(t, look):
    G = disc_geom(t)
    voice = voice_half(G["cx"], G["cy"], G["R"], G["a0"], G["p"])
    lines = "".join(line_slice(G["cx"], G["cy"], G["R"], G["a1"], y0, y1, G["p"]) for y0, y1 in G["bands"])
    if look == "mono":   # Apple's rule for the mono layer: the most recognisable part white, the rest grey
        return [("hi", voice, None), ("lo", lines, None)]
    return [("red", voice, None), ("ink", lines, None)]

def bare_mark(D):
    """The mark alone, D pixels across with no tile, for a window that shows it small: the same drawing on its own
    pixel grid. The 1024 one made small puts its gaps between pixels, and they turn grey. Returns the two paths."""
    n, R = DISC["lines"], D / 2
    g = max(1, round(DISC["gap"] * D / (2 * DISC["R"])))
    if (D - g) % 2: g += 1                              # both halves a whole number of pixels
    p = DISC["round"] * D / (2 * DISC["R"])
    if p < 0.5: p = 0
    a0 = (D - g) / 2
    lines, y = "", 0
    for h in line_heights(D, g, n):
        lines += line_slice(R, R, R, a0 + g, y, y + h, p); y += h + g
    return voice_half(R, R, R, a0, p), lines


# ---------------------------------------------------------------- the app icon's appearances
# default and dark are drawn; tinted is the mono layer (your voice white, the lines grey) on black, which the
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
# curves and slopes are smoothed. Mac numbers are points (the 2x file draws the same numbers twice as fine);
# Windows and GNOME numbers are pixels. At rest: the mark in one colour. The family's own signs say the rest:
# listening the five columns, writing the three dots lying down, needs you the yellow warning sign on its ink edge.
# The dots lie on the middle of the box, as the mark and the triangle do: on the ground they read as an item that
# has dropped. On a dark bar the triangle's edge is yellow too, as the sign's is on ink: an ink edge vanishes there
# and leaves the sign a pixel smaller all round.
#   mark: the disc's centre and radius, the cut down the middle (left, right), the three lines (top, bottom). The disc
#         is as tall as the box, a round shape's overshoot; the cut and the gaps are 2 wide, and at 20 the top and
#         bottom lines are a pixel taller than the middle one, which loses nothing to the curve.
#   sky: left edge, column width, gap, heights. dots: left edge, size, gap, top. need: apex, half base, ground, edge, the !
GLYPHS = {
    "mac": dict(box=(18, 16),
                mark=dict(c=(9, 8), R=8, cut=(8, 10), lines=((0, 4), (6, 10), (12, 16))),
                sky=dict(x=0, w=2, gap=2, hs=(8, 16, 11, 13, 5), ground=16),
                dots=dict(x=0, d=4, gap=3, y=6),
                need=dict(apex=(9, 0.5), half=9, ground=16, edge=1, bar=(8, 5, 10, 10), dot=(8, 11, 10, 13))),
    "16": dict(box=(16, 16),
               mark=dict(c=(8, 8), R=8, cut=(7, 9), lines=((0, 4), (6, 10), (12, 16))),
               sky=dict(x=1, w=2, gap=1, hs=(7, 15, 10, 12, 5), ground=15),
               dots=dict(x=0, d=4, gap=2, y=6),
               need=dict(apex=(8, 1), half=8, ground=15, edge=1, bar=(7, 5, 9, 10), dot=(7, 11, 9, 13))),
    "20": dict(box=(20, 20),
               mark=dict(c=(10, 10), R=9, cut=(9, 11), lines=((1, 6), (8, 12), (14, 19))),
               sky=dict(x=1, w=2, gap=2, hs=(9, 19, 13, 16, 6), ground=19),
               dots=dict(x=1, d=4, gap=3, y=8),
               need=dict(apex=(10, 1.5), half=10, ground=19, edge=1, bar=(9, 7, 11, 13), dot=(9, 14, 11, 16))),
    "24": dict(box=(24, 24),
               mark=dict(c=(12, 12), R=11, cut=(11, 13), lines=((1, 7), (9, 15), (17, 23))),
               sky=dict(x=0, w=3, gap=2, hs=(12, 23, 15, 19, 8), ground=23),
               dots=dict(x=0, d=6, gap=3, y=9),
               need=dict(apex=(12, 2), half=12, ground=23, edge=1.5, floor=2, bar=(11, 8, 13, 15), dot=(11, 17, 13, 19))),
}
STATES = (("ready", "ready"), ("listening", "listening"), ("writing", "writing"), ("needs", "needs you"))


def glyph_ops(kind, state, coloured):
    """The drawing as layers: (shape, geometry, role). A later layer covers the ones before it; 'cut' clears."""
    g = GLYPHS[kind]
    if state == "ready":
        m = g["mark"]; (cx, cy), R, (a0, a1) = m["c"], m["R"], m["cut"]
        far = cx + cy + 2 * R
        return ([("poly", disc_pts(cx, cy, R, -far, a0, -far, far), "fg")]
                + [("poly", disc_pts(cx, cy, R, a1, far, y0, y1), "fg") for y0, y1 in m["lines"]])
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
            ("rect", n["bar"], "mark"), ("rect", n["dot"], "mark")]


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
           "yellow": YEL if light else DYEL, "edge": INK if light else DYEL, "mark": INK}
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
    the dark icon style, swap its warm white tile for black, which the ink lines then disappear into. An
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
    """Windows and Linux keep the warm white tile behind the mark: its ink lines alone vanish on a dark taskbar."""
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


def write_desktop_page(px=28):
    """the mark at the top of the desktop window, in the page itself so it takes the page's colours"""
    page = ROOT / "apps/desktop/ui/index.html"
    voice, lines = bare_mark(px)
    mark = (f'<svg class="mark" viewBox="0 0 {px} {px}" role="img" aria-label="OpenRamble">\n'
            f'          <path class="voice" d="{voice}" />\n'
            f'          <path class="bars" d="{lines}" />\n'
            f'        </svg>')
    text, found = re.subn(r'<svg class="mark".*?</svg>', lambda _: mark, page.read_text(), flags=re.S)
    if found != 1:
        raise SystemExit(f"{page}: expected one mark, found {found}")
    page.write_text(text)


def write_android():
    """Android adaptive launcher icon (108dp viewport), monochrome themed icon,
    status-bar/Quick-Settings notification mark, mipmap fallbacks, and Play Store 512px PNG."""
    android_res = ROOT / "apps/android/app/src/main/res"
    drawable_dir = android_res / "drawable"
    values_dir = android_res / "values"
    anydpi_dir = android_res / "mipmap-anydpi-v26"
    store_dir = ROOT / "apps/android/store"
    for d in (drawable_dir, values_dir, anydpi_dir, store_dir):
        d.mkdir(parents=True, exist_ok=True)

    # Adaptive icon safe zone is central 66dp of 108dp. Scale 1024 canvas to 72dp centered at (54, 54).
    t = T(54 - 36, 54 - 36, 72, snap=False)
    G = disc_geom(t)
    voice = voice_half(G["cx"], G["cy"], G["R"], G["a0"], G["p"])
    lines = "".join(line_slice(G["cx"], G["cy"], G["R"], G["a1"], y0, y1, G["p"]) for y0, y1 in G["bands"])

    red_hex = "#FF" + RED.lstrip("#").upper()
    ink_hex = "#FF" + INK.lstrip("#").upper()
    page_hex = "#FF" + PAGE.lstrip("#").upper()

    (drawable_dir / "ic_launcher_foreground.xml").write_text(
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:width="108dp"\n'
        '    android:height="108dp"\n'
        '    android:viewportWidth="108"\n'
        '    android:viewportHeight="108">\n'
        f'    <path android:pathData="{voice}" android:fillColor="{red_hex}"/>\n'
        f'    <path android:pathData="{lines}" android:fillColor="{ink_hex}"/>\n'
        '</vector>\n'
    )
    (drawable_dir / "ic_launcher_monochrome.xml").write_text(
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:width="108dp"\n'
        '    android:height="108dp"\n'
        '    android:viewportWidth="108"\n'
        '    android:viewportHeight="108">\n'
        f'    <path android:pathData="{voice}" android:fillColor="#FF000000"/>\n'
        f'    <path android:pathData="{lines}" android:fillColor="#99000000"/>\n'
        '</vector>\n'
    )
    (values_dir / "ic_launcher_background.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<resources>\n'
        f'    <color name="ic_launcher_background">{page_hex}</color>\n'
        '</resources>\n'
    )
    adaptive_xml = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@drawable/ic_launcher_foreground"/>\n'
        '    <monochrome android:drawable="@drawable/ic_launcher_monochrome"/>\n'
        '</adaptive-icon>\n'
    )
    (anydpi_dir / "ic_launcher.xml").write_text(adaptive_xml)
    (anydpi_dir / "ic_launcher_round.xml").write_text(adaptive_xml)

    # Small monochrome status bar / Quick Settings tile mark on 24dp canvas
    v24, l24 = bare_mark(18)
    (drawable_dir / "ic_stat_openramble.xml").write_text(
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:width="24dp"\n'
        '    android:height="24dp"\n'
        '    android:viewportWidth="24"\n'
        '    android:viewportHeight="24">\n'
        '    <group android:translateX="3" android:translateY="3">\n'
        f'        <path android:pathData="{v24}" android:fillColor="#FFFFFFFF"/>\n'
        f'        <path android:pathData="{l24}" android:fillColor="#FFFFFFFF"/>\n'
        '    </group>\n'
        '</vector>\n'
    )

    # Legacy launcher mipmap PNGs
    for density, px in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
        mdir = android_res / f"mipmap-{density}"
        mdir.mkdir(parents=True, exist_ok=True)
        img = opaque(app_icon(px), PAGE)
        img.save(mdir / "ic_launcher.png")
        img.save(mdir / "ic_launcher_round.png")

    # Play Store 512x512 Hi-Res Icon (opaque warm white ground)
    opaque(app_icon(512), PAGE).save(store_dir / "play-icon-512.png")


if __name__ == "__main__":
    write_mac_icon()
    write_menu_bar()
    write_iphone_icon()
    write_desktop()
    write_desktop_page()
    write_android()
    print("wrote the Mac, iPhone, Android and desktop icons, the menu bar and the tray pictures, and the desktop page's mark")
