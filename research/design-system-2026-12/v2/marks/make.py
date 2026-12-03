#!/usr/bin/env python3
"""The mark: the app icon, the menu bar and tray glyphs, the wordmark.

Every drawing comes from the numbers in this file. The app icon is designed on a 1024 canvas, the mark on a module
of 32; each small size is drawn again from the same numbers, snapped to its own pixel grid. The menu bar and tray glyphs
are drawn on their own pixel grids. Writes marks/svg/*.svg, marks/png/*.png and parts/70-marks.html.

    python3 marks/make.py && python3 build.py 70
"""
import base64, io, math, pathlib
from PIL import Image, ImageDraw

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
(HERE / "svg").mkdir(exist_ok=True)
(HERE / "png").mkdir(exist_ok=True)

# the system's colours, fixed (an icon's artwork does not follow the page theme)
PAGE, INK = "#FBFAF6", "#161616"
RED, RIM, BLUE, YEL = "#E03A26", "#B02A1A", "#2456C8", "#F4C21C"
DRED, DRIM, DBLUE, DYEL = "#F0503A", "#B93522", "#4C7BEA", "#F7CD3A"
TINT_L, TINT_D = "#A65F1E", "#E89A52"          # an example tint a person might choose (not one of ours)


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


def art_through(t, look): return art_triangle(t, look, through=True)
def art_closed(t, look): return art_triangle(t, look, closed=True)
def art_stacked(t, look): return art_triangle(t, look, stacked=True)


# The mark: a disc, said and written. On the 1024 canvas, module 32: a disc 19 modules across (608), cut down the
# middle by a gap of 1.25 modules (40). The left half is your voice, red. The right half is cut by two more gaps of
# the same 40 into three lines 5.5 modules tall (176), ink: what you said, written. Every corner is rounded by 0.375
# module (12), as the toy's blocks are. Drawn again at every size up to 200 px: each gap a whole pixel, at least one;
# the pixels left over go to the top and bottom lines, which lose the most to the curve (an odd one to the middle).
DISC = dict(R=304, gap=40, lines=3, round=12)


def disc_geom(t):
    b = boost(t.S) if t.snap else 1.0
    k = t.k * b
    R, g, p = DISC["R"] * k, DISC["gap"] * k, DISC["round"] * k
    cx, cy, n = t.X(512), t.Y(512), DISC["lines"]
    if t.snap:
        g = max(1, round(g)); D = round(2 * R); R = D / 2
        top = round(cy - R); cy = top + R
        a0 = round(cx - g / 2); cx = a0 + g / 2
        h, extra = divmod(D - (n - 1) * g, n)
        hs = [h] * n
        if extra == 1: hs[n // 2] += 1
        elif extra == 2: hs[0] += 1; hs[-1] += 1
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


def half_ring(cx, cy, R, r, up):
    s0, s1 = (1, 0) if up else (0, 1)
    return f"M{f(cx - R)} {f(cy)}A{f(R)} {f(R)} 0 0 {s0} {f(cx + R)} {f(cy)}H{f(cx + r)}A{f(r)} {f(r)} 0 0 {s1} {f(cx - r)} {f(cy)}Z"


def art_wave(t, look):
    """Two half rings: the red one over the line, the ink one under it."""
    k = t.k; R, r, g = 216, 88, 24
    c1 = 512 - (R + r) / 2
    voice = half_ring(t.X(c1), t.Y(512 - g / 2), R * k, r * k, True)
    words = half_ring(t.X(c1 + R + r), t.Y(512 + g / 2), R * k, r * k, False)
    return [("hi", voice, None), ("lo", words, None)] if look == "mono" else [("red", voice, None), ("ink", words, None)]


def art_mic(t, look):
    """The microphone from the kit: a red capsule in an ink cradle on a stand."""
    k = t.k
    cap = rrect(t.X(416), t.Y(184), t.X(608), t.Y(552), 96 * k)
    stand = (half_ring(t.X(512), t.Y(456), 208 * k, 144 * k, False) + rrect(t.X(480), t.Y(660), t.X(544), t.Y(744))
             + rrect(t.X(384), t.Y(744), t.X(640), t.Y(808), 20 * k))
    return [("hi", cap, None), ("lo", stand, None)] if look == "mono" else [("red", cap, None), ("ink", stand, None)]


def art_quotes(t, look):
    """Two closing quotation marks: a disc with a triangle tail, drawn twice."""
    k = t.k; R, sep = 150, 172
    out, role = [], ("hi" if look == "mono" else "red")
    for mx in (512 - sep, 512 + sep):
        cx, cy, r = t.X(mx + 12), t.Y(512 - 0.62 * R), R * k
        tail = rpoly([(cx + r, cy), (cx - 0.95 * r, cy + 2.15 * r), (cx - 0.6 * r, cy + 0.8 * r)], 10 * k)
        out += [(role, circle(cx, cy, r), None), (role, tail, None)]
    return out


def art_stop(t, look):
    k = t.k; h, lg, r = 96, 64, 16
    lines = [[(208, 592), (624, 816)], [(208, 400), (432, 816)], [(208, 512)]]
    y = 512 - (3 * h + 2 * lg) / 2
    slabs = []
    for row in lines:
        for x0, x1 in row:
            slabs.append(rrect(t.X(x0), t.Y(y), t.X(x1), t.Y(y + h), r * k))
        y += h + lg
    y -= h + lg
    dot = circle(t.X(512 + 48 + h / 2), t.Y(y + h / 2), h / 2 * k)
    if look == "mono":
        return [("lo", "".join(slabs), None), ("hi", dot, None)]
    return [("ink", "".join(slabs), None), ("red", dot, None)]


def art_cursor(t, look):
    k = t.k
    bar = rrect(t.X(328), t.Y(208), t.X(424), t.Y(816), 16 * k)
    dot = circle(t.X(600), t.Y(816 - 128), 128 * k)
    if look == "mono":
        return [("lo", bar, None), ("hi", dot, None)]
    return [("ink", bar, None), ("red", dot, None)]


def art_record(t, look):
    k = t.k; d = 544; rim = d / 14
    cy = 512 - rim / 2
    if look == "mono":
        return [("lo", circle(t.X(512), t.Y(cy + rim), d / 2 * k), None), ("hi", circle(t.X(512), t.Y(cy), d / 2 * k), None)]
    return [("rim", circle(t.X(512), t.Y(cy + rim), d / 2 * k), None), ("red", circle(t.X(512), t.Y(cy), d / 2 * k), None)]


def art_press(t, look):
    k = t.k; d = 384; rim = d / 14 / 2
    base = rrect(t.X(192), t.Y(672), t.X(832), t.Y(768), 16 * k)
    cy = 672 - rim - d / 2
    disc, rimd = circle(t.X(512), t.Y(cy), d / 2 * k), circle(t.X(512), t.Y(cy + rim), d / 2 * k)
    if look == "mono":
        return [("lo", base, None), ("lo", rimd, None), ("hi", disc, None)]
    return [("ink", base, None), ("rim", rimd, None), ("red", disc, None)]


def art_caret(t, look):
    """The proofreader's caret, which means insert here: an ink chevron with the voice standing under it."""
    k = t.k; th = 104
    apex, bl, br = (512, 200), (176, 784), (848, 784)
    ia = (512, 200 + th / math.sin(math.radians(30)))
    ibl, ibr = (176 + th / math.sin(math.radians(60)), 784), (848 - th / math.sin(math.radians(60)), 784)
    P = lambda p: (t.X(p[0]), t.Y(p[1]))
    legs = rpoly([P(apex), P(ia), P(ibl), P(bl)], 28 * k) + rpoly([P(apex), P(br), P(ibr), P(ia)], 28 * k)
    cols = "".join(rrect(t.X(400 + i * 96), t.Y(784 - h), t.X(464 + i * 96), t.Y(784), 10 * k) for i, h in enumerate((96, 208, 144)))
    if look == "mono":
        return [("hi", legs, None), ("hi", cols, None)]
    return [("ink", legs, None), ("red", cols, None)]


CANDS = {
    "mark": art_mark, "through": art_through, "wave": art_wave, "mic": art_mic,
    "triangle": art_triangle, "quotes": art_quotes, "closed": art_closed, "stacked": art_stacked,
    "stop": art_stop, "cursor": art_cursor, "record": art_record, "press": art_press, "caret": art_caret,
}

# the six appearances. default and dark are drawn; the four clear and tinted ones come from one mono layer, as on iOS 26
LOOKS = {
    "default":      dict(tile=PAGE, art="full", map={"ink": INK, "red": RED, "rim": RIM}),
    "dark":         dict(tile="#161616", art="full", map={"ink": PAGE, "red": DRED, "rim": DRIM}),
    "clear light":  dict(tile="rgba(255,255,255,.42)", edge="rgba(255,255,255,.7)", art="mono", map={"hi": "rgba(22,22,22,.8)", "lo": "rgba(22,22,22,.3)"}),
    "clear dark":   dict(tile="rgba(10,10,12,.42)", edge="rgba(255,255,255,.28)", art="mono", map={"hi": "rgba(255,255,255,.95)", "lo": "rgba(255,255,255,.34)"}),
    "tinted light": dict(tile="rgba(255,236,214,.62)", edge="rgba(255,255,255,.7)", art="mono", map={"hi": TINT_L, "lo": "rgba(166,95,30,.36)"}),
    "tinted dark":  dict(tile="rgba(16,14,12,.7)", edge="rgba(255,255,255,.22)", art="mono", map={"hi": TINT_D, "lo": "rgba(232,154,82,.38)"}),
}


def icon(cand, px, look="default", mac=False, label=None, cls="mk-ic"):
    """One app icon as inline SVG. px = drawn size. Large sizes are exact vectors; 200 px and under are snapped to pixels.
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
    for role, d, rule in CANDS[cand](t, "mono" if L["art"] == "mono" else "full"):
        fr = f' fill-rule="{rule}"' if rule else ""
        parts.append(f'<path d="{d}" fill="{L["map"][role]}"{fr}/>')
    if "edge" in L:
        parts.append(f'<path d="{sq}" fill="none" stroke="{L["edge"]}" stroke-width="{f(max(1, N * 0.012))}"/>')
    aria = f' role="img" aria-label="{label}"' if label else ' aria-hidden="true"'
    return f'<svg class="{cls}" viewBox="0 0 {f(N)} {f(N)}" width="{px}" height="{px}"{aria}>{"".join(parts)}</svg>'


def bare_mark(mono=False, cls="mk-lock"):
    """The mark without a tile, for the lockup: the red half and the ink lines, in the page's own ink and red.
    mono: one colour; the gaps keep the half and the lines apart, so the drawing is the same."""
    t = T(0, 0, 1024)
    G = disc_geom(t)
    (_, voice, _), (_, lines, _) = art_mark(t, "full")
    vb = f'{f(G["cx"] - G["R"])} {f(G["cy"] - G["R"])} {f(2 * G["R"])} {f(2 * G["R"])}'
    return (f'<svg class="{cls}" viewBox="{vb}" aria-hidden="true"><path d="{voice}" fill="{"var(--ink)" if mono else "var(--red)"}"/>'
            f'<path d="{lines}" fill="var(--ink)"/></svg>')


def placeholder(px, fill):
    return f'<svg class="mk-ic" viewBox="0 0 {px} {px}" width="{px}" height="{px}" aria-hidden="true"><path d="{squircle(0, 0, px, px, 0.2237 * px)}" style="fill:{fill}"/></svg>'


# ---------------------------------------------------------------- menu bar and tray: one picture per state
# Each size is its own drawing on its own pixel grid: every edge that can sit on a whole pixel does, only the
# curves and slopes are smoothed. Mac numbers are points (the 2x file draws the same numbers twice as fine);
# Windows and GNOME numbers are pixels. At rest: the mark in one colour. The family's own signs say the rest:
# listening the five columns, writing the three dots lying down, needs you the yellow warning sign on its ink edge.
#   mark: the disc's centre and radius, the cut down the middle (left, right), the three lines (top, bottom). The disc
#         is as tall as the box, a round shape's overshoot; the cut and the gaps are 2 wide, and at 20 the top and
#         bottom lines are a pixel taller than the middle one, which loses nothing to the curve.
#   sky: left edge, column width, gap, heights. dots: left edge, size, gap, top. need: apex, half base, ground, edge, the !
GLYPHS = {
    "mac": dict(box=(18, 16),
                mark=dict(c=(9, 8), R=8, cut=(8, 10), lines=((0, 4), (6, 10), (12, 16))),
                sky=dict(x=0, w=2, gap=2, hs=(8, 16, 11, 13, 5), ground=16),
                dots=dict(x=0, d=4, gap=3, y=12),
                need=dict(apex=(9, 0.5), half=9, ground=16, edge=1, bar=(8, 5, 10, 10), dot=(8, 11, 10, 13))),
    "16": dict(box=(16, 16),
               mark=dict(c=(8, 8), R=8, cut=(7, 9), lines=((0, 4), (6, 10), (12, 16))),
               sky=dict(x=1, w=2, gap=1, hs=(7, 15, 10, 12, 5), ground=15),
               dots=dict(x=0, d=4, gap=2, y=11),
               need=dict(apex=(8, 1), half=8, ground=15, edge=1, bar=(7, 5, 9, 10), dot=(7, 11, 9, 13))),
    "20": dict(box=(20, 20),
               mark=dict(c=(10, 10), R=9, cut=(9, 11), lines=((1, 6), (8, 12), (14, 19))),
               sky=dict(x=1, w=2, gap=2, hs=(9, 19, 13, 16, 6), ground=19),
               dots=dict(x=1, d=4, gap=3, y=15),
               need=dict(apex=(10, 1.5), half=10, ground=19, edge=1, bar=(9, 7, 11, 13), dot=(9, 14, 11, 16))),
    "24": dict(box=(24, 24),
               mark=dict(c=(12, 12), R=11, cut=(11, 13), lines=((1, 7), (9, 15), (17, 23))),
               sky=dict(x=0, w=3, gap=2, hs=(12, 23, 15, 19, 8), ground=23),
               dots=dict(x=0, d=6, gap=3, y=17),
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


# bar colours: macOS 26 menu bar over a light and a dark desktop, the Windows 11 taskbar, the GNOME top bar
BARS = {"mac light": "#ECE9E3", "mac dark": "#262626", "win light": "#EEEEEE", "win dark": "#1F1F1F", "gnome": "#000000"}
TEMPLATE = {"mac light": INK, "mac dark": PAGE, "win light": INK, "win dark": PAGE, "gnome": "#FFFFFF"}


def glyph(kind, state, bar, coloured, scale):
    light = bar in ("mac light", "win light")
    pal = {"fg": TEMPLATE[bar], "red": RED if light else DRED, "blue": BLUE if light else DBLUE,
           "yellow": YEL if light else DYEL, "edge": INK}
    return raster(kind, state, pal, coloured and state != "ready", scale)


def png_uri(img):
    buf = io.BytesIO(); img.save(buf, "PNG", optimize=True)
    return "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()


def zoom(img, bg, n=6):
    """The 1x pixels on their bar, n times larger, with a faint pixel grid."""
    base = Image.new("RGBA", img.size, bg); base.alpha_composite(img)
    big = base.resize((img.width * n, img.height * n), Image.NEAREST)
    lum = sum(int(bg[i:i + 2], 16) for i in (1, 3, 5)) / 3
    grid = (0, 0, 0, 26) if lum > 128 else (255, 255, 255, 30)
    over = Image.new("RGBA", big.size, (0, 0, 0, 0)); g = ImageDraw.Draw(over)
    for x in range(n, big.width, n): g.line([(x, 0), (x, big.height)], fill=grid)
    for y in range(n, big.height, n): g.line([(0, y), (big.width, y)], fill=grid)
    big.alpha_composite(over)
    return big


# ---------------------------------------------------------------- block letters (the 1920s test)
def ring(cx, cy, R, r):
    return circle(cx, cy, R) + circle(cx, cy, r)


def sector(cx, cy, R, r, a0, a1):
    """A piece of a ring between angles a0 and a1 (degrees, 0 = right, counter-clockwise, y up)."""
    P = lambda rad, a: (cx + rad * math.cos(math.radians(a)), cy - rad * math.sin(math.radians(a)))
    large = 1 if (a1 - a0) % 360 > 180 else 0
    p0, p1, q1, q0 = P(R, a0), P(R, a1), P(r, a1), P(r, a0)
    return (f"M{f(p0[0])} {f(p0[1])}A{f(R)} {f(R)} 0 {large} 0 {f(p1[0])} {f(p1[1])}L{f(q1[0])} {f(q1[1])}"
            f"A{f(r)} {f(r)} 0 {large} 1 {f(q0[0])} {f(q0[1])}Z")


def block_word(u=10):
    """'openramble' from discs, half-discs, quarter-discs and bars on a grid: x-height 4, stroke 1, ascender 6."""
    base = 6 * u
    x, paths = 0, []
    def bar(x0, y0, x1, y1): paths.append(rrect(x + x0 * u, base - y1 * u, x + x1 * u, base - y0 * u))
    def rg(cx, cy): paths.append(ring(x + cx * u, base - cy * u, 2 * u, u))
    def sec(cx, cy, a0, a1): paths.append(sector(x + cx * u, base - cy * u, 2 * u, u, a0, a1))
    sp = 0.9
    rg(2, 2); x += (4 + sp) * u                                                      # o
    rg(2, 2); bar(0, -2, 1, 2); x += (4 + sp) * u                                    # p
    sec(2, 2, 0, 180); sec(2, 2, 180, 270); bar(0.6, 1.5, 3.4, 2.5); x += (4 + sp) * u   # e
    bar(0, 0, 1, 2.02); sec(2, 2, 0, 180); bar(3, 0, 4, 2.02); x += (4 + sp) * u      # n
    bar(0, 0, 1, 2.02); sec(2, 2, 90, 180); sec(2, 2, 40, 90); x += (3.5 + sp) * u    # r
    rg(2, 2); bar(3, 0, 4, 2.02); x += (4 + sp) * u                                  # a
    bar(0, 0, 1, 2.02); sec(2, 2, 0, 180); sec(5, 2, 0, 180); bar(3, 0, 4, 2.02); bar(6, 0, 7, 2.02); x += (7 + sp) * u  # m
    rg(2, 2); bar(0, 2, 1, 6); x += (4 + sp) * u                                     # b
    bar(0, 0, 1, 6); x += (1 + sp) * u                                               # l
    sec(2, 2, 0, 180); sec(2, 2, 180, 270); bar(0.6, 1.5, 3.4, 2.5); x += 4 * u       # e
    body = "".join(f'<path d="{p}" fill-rule="evenodd"/>' for p in paths)
    return x, 8 * u, body


# ---------------------------------------------------------------- files and the page part
# the menu bar and tray table: platform, bar, colour, glyph size, the label on its first line
ROWS = [("mac", "mac light", False, "Mac", "menu bar, one colour", "light bar"), ("mac", "mac dark", False, "", "", "dark bar"),
        ("mac", "mac light", True, "Mac", "menu bar, with colour", "light bar"), ("mac", "mac dark", True, "", "", "dark bar"),
        ("16", "win light", True, "Windows", "tray, 16 px", "light bar"), ("16", "win dark", True, "", "", "dark bar"),
        ("20", "win light", True, "Windows", "tray, 20 px", "light bar"), ("20", "win dark", True, "", "", "dark bar"),
        ("24", "win light", True, "Windows", "tray, 24 px", "light bar"), ("24", "win dark", True, "", "", "dark bar"),
        ("16", "gnome", False, "GNOME", "top bar, one colour", "")]
ZOOM = {"mac": 6, "16": 6, "20": 5, "24": 4}


def write_files():
    for old in [*(HERE / "svg").glob("*.svg"), *(HERE / "png").glob("*.png")]:
        old.unlink()                                   # only this script's own output
    for look in LOOKS:
        (HERE / "svg" / f"app-icon-{look.replace(' ', '-')}.svg").write_text(
            icon("mark", 1024, look).replace('class="mk-ic" ', 'xmlns="http://www.w3.org/2000/svg" '))
    (HERE / "svg" / "app-icon-mac.svg").write_text(icon("mark", 1024, mac=True).replace('class="mk-ic" ', 'xmlns="http://www.w3.org/2000/svg" '))
    for mono in (False, True):
        svg = bare_mark(mono).replace('class="mk-lock" ', 'xmlns="http://www.w3.org/2000/svg" ')
        svg = svg.replace("var(--ink)", INK).replace("var(--red)", RED)
        (HERE / "svg" / f"mark{'-one-colour' if mono else ''}.svg").write_text(svg)
    done = set()
    for kind, bar, col, *_ in ROWS:
        for st, _ in STATES:
            for sc in (1, 2):
                name = f"{'mac' if kind == 'mac' else 'tray-' + kind}-{st}-{bar.split()[-1]}{'-colour' if col else ''}@{sc}x.png"
                if name in done: continue
                done.add(name)
                glyph(kind, st, bar, col, sc).save(HERE / "png" / name)


def lockup(cls, mono=False):
    return f'<p class="mk-wm {cls}" role="img" aria-label="openramble">{bare_mark(mono)}<span>openr<span class="mk-k">amble</span></span></p>'


def page():
    H = []
    a = H.append
    a('<section id="marks">')
    a('<h2>the mark</h2>')
    a('<p class="why">One disc: half of it your voice, half of it the lines it becomes.</p>')

    # the mark: hero, size ladder, six looks, the home screen
    a('<div class="mk-fin">')
    a(f'<div class="mk-hero mk-stage"><figure>{icon("mark", 300, label="app icon, iPhone")}<figcaption>iPhone</figcaption></figure>'
      f'<figure>{icon("mark", 300, mac=True, label="app icon, Mac")}<figcaption>Mac</figcaption></figure></div>')
    a('<div class="mk-ladder mk-stage"><div class="mk-lg">')
    for px in (180, 120, 60, 40, 29):
        a(f'<figure>{icon("mark", px)}<figcaption>{px}</figcaption></figure>')
    a('</div><i class="mk-sep"></i><div class="mk-lg">')
    for px in (128, 32, 16):
        a(f'<figure>{icon("mark", px, mac=True)}<figcaption>{"Mac " if px == 128 else ""}{px}</figcaption></figure>')
    a('</div></div>')
    a('<div class="mk-looks">')
    for look in ("default", "dark", "clear light", "clear dark", "tinted light", "tinted dark"):
        wall = "mk-wl" if look in ("default", "clear light", "tinted light") else "mk-wd"
        a(f'<figure><div class="mk-wall {wall}">{icon("mark", 96, look)}</div><figcaption>{look}</figcaption></figure>')
    a('</div>')
    a('<div class="mk-home mk-stage">')
    for fill in ("var(--soft-3)", "var(--edge)", None, "var(--soft-3)"):
        ic = placeholder(60, fill) if fill else icon("mark", 60)
        lab = '<span>OpenRamble</span>' if not fill else '<span class="mk-ghost"></span>'
        a(f'<figure>{ic}{lab}</figure>')
    a('</div>')
    a('</div>')

    # menu bar and tray
    a('<h3>menu bar and tray</h3>')
    a('<p class="note mk-note">One picture per state, never animated. Done goes back to ready.</p>')
    a('<div class="mk-bars">')
    a('<div class="mk-bh"><span></span>' + "".join(f"<span>{n}</span>" for _, n in STATES) + '</div>')
    for kind, bar, col, name, sub, ground in ROWS:
        bg = BARS[bar]
        w, h = GLYPHS[kind]["box"]
        cells = []
        for st, n in STATES:
            g1, g2 = glyph(kind, st, bar, col, 1), glyph(kind, st, bar, col, 2)
            z = zoom(g1, bg, ZOOM[kind])
            cells.append(f'<span class="mk-cell" data-s="{n}"><span class="mk-chip" style="background:{bg}">'
                         f'<img src="{png_uri(g1)}" srcset="{png_uri(g1)} 1x, {png_uri(g2)} 2x" width="{w}" height="{h}" alt="{n}"></span>'
                         f'<img class="mk-z" src="{png_uri(z)}" width="{z.width}" height="{z.height}" alt=""></span>')
        label = f'<span><b>{name}</b><small>{sub}</small><small>{ground}</small></span>' if name else f'<span><small>{ground}</small></span>'
        a(f'<div class="{"mk-dk" if bar in ("mac dark", "win dark", "gnome") else "mk-lt"}">{label}{"".join(cells)}</div>')
    a('</div>')

    # the name: the disc stands on the baseline and reaches just past the ascenders, as a round letter overshoots
    a('<h3>the name</h3>')
    a(f'<div class="mk-wbig">{lockup("mk-wm-x")}</div>')
    a('<div class="mk-wrow">'
      f'<figure><div class="mk-space">{lockup("mk-wm-m")}</div><figcaption>Clear space: half the mark on every side.</figcaption></figure>'
      f'<figure>{lockup("mk-wm-m", True)}<figcaption>One colour.</figcaption></figure>'
      f'<figure>{lockup("mk-wm-s")}<figcaption>Smallest, 20 px.</figcaption></figure>'
      '</div>')

    # what lost: closed, at the very end
    a('<details class="mk-lost-all"><summary>what lost, and why</summary>')
    a('<div class="mk-lost">')
    lost = [
        ("through", "The triangle with your voice out through its point: it splits the triangle in two and reads as a glitch, a rocket or a warning sign with a flag."),
        ("wave", "Two half rings, a sound wave: one lovely gesture, but wide and low in its tile, and a tilde is anybody's."),
        ("mic", "The microphone from the kit: everyone knows it, which is the trouble. It is the system's own symbol, and every dictation app has one."),
        ("quotes", "Two red quotation marks: what you said, written down. Clear, but every quote icon looks like it, and it has no inside to show a state."),
        ("triangle", "Three red columns inside the triangle: a bar chart, and the outline is the warning sign."),
        ("closed", "The columns on a base, as first drawn: in one colour it is the warning sign."),
        ("stacked", "The columns as stacked blocks: below 60 px the gaps fill in."),
        ("stop", "Words ending in a red full stop: a notes app with a badge."),
        ("cursor", "A cursor with your voice at its foot: reads as the letter b."),
        ("record", "The record block alone: every recorder has one."),
        ("press", "A red block mid-press: the big red button."),
        ("caret", "The insert mark over the voice: reads as the letter A."),
    ]
    for c, why in lost:
        a(f'<figure><div class="mk-pair">{icon(c, 72)}{icon(c, 29)}{icon(c, 72, "clear dark", cls="mk-ic mk-mono")}</div><figcaption>{why}</figcaption></figure>')
    a('</div>')
    a('<div class="mk-wtry">')
    W, Hh, body = block_word(10)
    tries = [
        ('<p class="mk-wm mk-wm-t">openramble</p>', "The word alone: right, but anyone could set it."),
        ('<p class="mk-wm mk-wm-t"><i class="mk-o"></i>penramble</p>', "The record block as the o: reads as a bullet, and in one colour it is one."),
        (f'<svg class="mk-blk" viewBox="0 0 {f(W)} {f(Hh)}" fill="currentColor" aria-hidden="true">{body}</svg>',
         "Built from blocks: charming, but too light beside the mark, and its e is a guess."),
    ]
    for html, why in tries:
        a(f'<figure><div class="mk-tw">{html}</div><figcaption>{why}</figcaption></figure>')
    a('</div>')
    a('</details>')
    a('</section>')
    return "\n".join(H)


if __name__ == "__main__":
    write_files()
    (ROOT / "parts" / "70-marks.html").write_text(page() + "\n")
    print("wrote parts/70-marks.html")
