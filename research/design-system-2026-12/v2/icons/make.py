#!/usr/bin/env python3
"""Bauspiel signs and icons, built from the block kit.

    python3 icons/make.py

writes icons/svg/*.svg, css/icons.css and parts/20-icons.html. Plain Python, no dependencies.

Every drawing sits on a 24 unit canvas (the wide signs on 30 by 24) and is put together from at most four kit
pieces: block, disc, ring, triangle, half disc, quarter disc, bar, dot. A piece may keep the 2 unit gap from
whatever lies under it; a cut takes a piece away. Where the 24 drawing clogs at 16 px, a 16 px drawing of its own
is given on a 16 unit canvas, where one unit is one pixel."""
import math, pathlib

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent

# ------------------------------------------------------------------ numbers and rules
def num(v):
    v = round(v + 0.0, 3)
    s = f"{v:.3f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s

def rad(short):
    """one corner radius rule: a sixth of the short side, to the half unit, never under 0.5 or over 3"""
    return max(0.5, min(3.0, math.floor(short / 3 + 0.5) / 2))

def rot(p, a, c):
    a = math.radians(a); x, y = p[0] - c[0], p[1] - c[1]
    return (c[0] + x * math.cos(a) - y * math.sin(a), c[1] + x * math.sin(a) + y * math.cos(a))

# ------------------------------------------------------------------ the kit, as exact outlines
class Poly:
    """a straight sided piece with rounded corners: block, bar, triangle"""
    def __init__(s, pts, r=0.0):
        s.pts = [(float(x), float(y)) for x, y in pts]
        s.r = list(r) if isinstance(r, (list, tuple)) else [float(r)] * len(s.pts)
    def area(s):
        p = s.pts; return sum(p[i][0] * p[(i + 1) % len(p)][1] - p[(i + 1) % len(p)][0] * p[i][1] for i in range(len(p))) / 2
    def turned(s, a, c=(12, 12)):
        return Poly([rot(p, a, c) for p in s.pts], s.r)
    def moved(s, dx, dy):
        return Poly([(x + dx, y + dy) for x, y in s.pts], s.r)
    def box(s):
        xs = [p[0] for p in s.pts]; ys = [p[1] for p in s.pts]; return min(xs), min(ys), max(xs), max(ys)
    def grown(s, g):
        """the same piece, g units bigger all round (negative: smaller). Corners stay concentric."""
        p, n, sg = s.pts, len(s.pts), (1 if s.area() > 0 else -1)
        lines = []
        for i in range(n):
            a, b = p[i], p[(i + 1) % n]; dx, dy = b[0] - a[0], b[1] - a[1]; L = math.hypot(dx, dy)
            nx, ny = (dy / L, -dx / L) if sg > 0 else (-dy / L, dx / L)
            lines.append(((a[0] + nx * g, a[1] + ny * g), (dx, dy)))
        out, rr = [], []
        for i in range(n):
            (p1, d1), (p2, d2) = lines[i - 1], lines[i]
            den = d1[0] * d2[1] - d1[1] * d2[0]
            t = ((p2[0] - p1[0]) * d2[1] - (p2[1] - p1[1]) * d2[0]) / den
            out.append((p1[0] + d1[0] * t, p1[1] + d1[1] * t))
            a, b, c = p[i - 1], p[i], p[(i + 1) % n]
            z = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
            convex = (z > 0) == (sg > 0)
            rr.append(max(0.0, s.r[i] + g) if convex else max(0.0, s.r[i] - g))
        return Poly(out, rr)
    def d(s):
        p, n = s.pts, len(s.pts); segs = []
        for i in range(n):
            a, b, c = p[i - 1], p[i], p[(i + 1) % n]
            v1 = (a[0] - b[0], a[1] - b[1]); v2 = (c[0] - b[0], c[1] - b[1])
            l1, l2 = math.hypot(*v1), math.hypot(*v2)
            u1, u2 = (v1[0] / l1, v1[1] / l1), (v2[0] / l2, v2[1] / l2)
            ang = math.acos(max(-1, min(1, u1[0] * u2[0] + u1[1] * u2[1])))
            r = s.r[i]
            if r <= 0 or ang > math.pi - 1e-6:
                segs.append((b, b, 0, 0)); continue
            t = r / math.tan(ang / 2)
            lim = min(l1, l2) / 2
            if t > lim: t = lim; r = t * math.tan(ang / 2)
            z = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
            segs.append(((b[0] + u1[0] * t, b[1] + u1[1] * t), (b[0] + u2[0] * t, b[1] + u2[1] * t), r, 1 if z > 0 else 0))
        out = []
        for i, (a, b, r, sw) in enumerate(segs):
            out.append(("M" if i == 0 else "L") + num(a[0]) + " " + num(a[1]))
            if r > 0: out.append(f"A{num(r)} {num(r)} 0 0 {sw} {num(b[0])} {num(b[1])}")
        return "".join(out) + "Z"
    rule = None

class Disc:
    """disc, or ring when it has a hole"""
    def __init__(s, cx, cy, r, hole=0.0):
        s.cx, s.cy, s.r, s.hole = cx, cy, r, hole
        s.rule = "evenodd" if hole else None
    def turned(s, a, c=(12, 12)):
        x, y = rot((s.cx, s.cy), a, c); return Disc(x, y, s.r, s.hole)
    def moved(s, dx, dy): return Disc(s.cx + dx, s.cy + dy, s.r, s.hole)
    def grown(s, g): return Disc(s.cx, s.cy, s.r + g)
    def box(s): return s.cx - s.r, s.cy - s.r, s.cx + s.r, s.cy + s.r
    @staticmethod
    def circle(cx, cy, r):
        return (f"M{num(cx - r)} {num(cy)}A{num(r)} {num(r)} 0 1 0 {num(cx + r)} {num(cy)}"
                f"A{num(r)} {num(r)} 0 1 0 {num(cx - r)} {num(cy)}Z")
    def d(s):
        return Disc.circle(s.cx, s.cy, s.r) + (Disc.circle(s.cx, s.cy, s.hole) if s.hole else "")

class Arc:
    """part of a ring (half ring, wave) or of a disc (half disc, quarter disc) when it has no hole.
    Angles in degrees on the screen: 0 points right, 90 points down."""
    def __init__(s, cx, cy, ro, ri, a0, a1):
        s.cx, s.cy, s.ro, s.ri, s.a0, s.a1 = cx, cy, ro, ri, a0, a1
    rule = None
    def p(s, r, a): a = math.radians(a); return num(s.cx + r * math.cos(a)) + " " + num(s.cy + r * math.sin(a))
    def turned(s, a, c=(12, 12)):
        x, y = rot((s.cx, s.cy), a, c); return Arc(x, y, s.ro, s.ri, s.a0 + a, s.a1 + a)
    def moved(s, dx, dy): return Arc(s.cx + dx, s.cy + dy, s.ro, s.ri, s.a0, s.a1)
    def grown(s, g): raise NotImplementedError("a gap around an arc is never needed")
    def box(s): return s.cx - s.ro, s.cy - s.ro, s.cx + s.ro, s.cy + s.ro
    def d(s):
        big = 1 if s.a1 - s.a0 > 180 else 0
        if s.ri <= 0:
            return f"M{num(s.cx)} {num(s.cy)}L{s.p(s.ro, s.a0)}A{num(s.ro)} {num(s.ro)} 0 {big} 1 {s.p(s.ro, s.a1)}Z"
        return (f"M{s.p(s.ro, s.a0)}A{num(s.ro)} {num(s.ro)} 0 {big} 1 {s.p(s.ro, s.a1)}"
                f"L{s.p(s.ri, s.a1)}A{num(s.ri)} {num(s.ri)} 0 {big} 0 {s.p(s.ri, s.a0)}Z")

# the pieces, named as the kit names them
def block(x, y, w, h, r=None):
    return Poly([(x, y), (x + w, y), (x + w, y + h), (x, y + h)], rad(min(w, h)) if r is None else r)
bar = block
def tri(a, b, c, r=1.0): return Poly([a, b, c], r)
def disc(cx, cy, d): return Disc(cx, cy, d / 2)
def ring(cx, cy, d, t): return Disc(cx, cy, d / 2, d / 2 - t)
def dot(cx, cy, d=3): return Disc(cx, cy, d / 2)
def half(cx, cy, d, a0=0): return Arc(cx, cy, d / 2, 0, a0, a0 + 180)
def quarter(cx, cy, r, a0=0): return Arc(cx, cy, r, 0, a0, a0 + 90)
def turned_block(cx, cy, w, h, a, r=None):
    return block(cx - w / 2, cy - h / 2, w, h, r).turned(a, (cx, cy))
def centred(shapes, cx, cy):
    bs = [s.box() for s in shapes]
    x0, y0, x1, y1 = min(b[0] for b in bs), min(b[1] for b in bs), max(b[2] for b in bs), max(b[3] for b in bs)
    dx, dy = cx - (x0 + x1) / 2, cy - (y0 + y1) / 2
    return [s.moved(dx, dy) for s in shapes]

def tick(short, long, t, cx, cy, dx=0.0, dy=0.0):
    """the tick: two slabs t thick, arms short and long (outer edges), turned 45 degrees and centred by its box"""
    L = Poly([(0, 0), (long, 0), (long, -t), (t, -t), (t, -short), (0, -short)], [0.5, 0.5, 0.5, 0, 0.5, 0.5]).turned(-45, (0, 0))
    return centred([L], cx + dx, cy + dy)[0]

# ------------------------------------------------------------------ drawing: pieces laid in order
def add(shapes, tone="ink", gap=0):
    shapes = shapes if isinstance(shapes, list) else [shapes]
    ops = [("cut", [s.grown(gap) for s in shapes])] if gap else []
    return ops + [("add", shapes, tone)]
def cut(shapes):
    return [("cut", shapes if isinstance(shapes, list) else [shapes])]
def draw(*ops):
    out = []
    for o in ops: out += o
    return out

_uid = [0]
FILL_CUT = 'fill="#000"'
def paths(shapes, fill):
    return "".join(f'<path d="{s.d()}"' + (f' fill-rule="{s.rule}"' if s.rule else "") + (f" {fill}" if fill else "") + "/>" for s in shapes)

def inner(ops, W, H, paint, prefix="k"):
    """svg markup for the pieces. paint(tone) gives the fill attribute, or None to leave that tone out
    (its cuts still apply). A cut applies to everything laid before it."""
    defs, body, cuts = [], "", []
    def flush():
        nonlocal body
        if cuts and body:
            _uid[0] += 1; mid = f"{prefix}{_uid[0]}"
            defs.append(f'<mask id="{mid}" maskUnits="userSpaceOnUse" x="-4" y="-4" width="{W + 8}" height="{H + 8}">'
                        f'<rect x="-4" y="-4" width="{W + 8}" height="{H + 8}" fill="#fff"/>{paths(cuts, FILL_CUT)}</mask>')
            body = f'<g mask="url(#{mid})">{body}</g>'
        cuts.clear()
    for op in ops:
        if op[0] == "cut": cuts.extend(op[1]); continue
        flush()
        fill = paint(op[2])
        if fill is None: continue
        body += paths(op[1], fill)
    flush()
    return ("<defs>" + "".join(defs) + "</defs>" if defs else "") + body

TOKEN = {"red": "--red", "blue": "--blue", "green": "--green", "yellow": "--yellow", "edge": "--yellow-edge", "mark": "--on-yellow", "ink": "--ink"}
HEX = {"red": "#E03A26", "blue": "#2456C8", "green": "#2F8F5B", "yellow": "#F4C21C", "edge": "#161616", "mark": "#161616", "ink": "#161616"}

def svg_file(ops, W=24, H=24):
    """a file that works alone (light palette) and picks up the tokens when it sits in a page"""
    def paint(t):
        return "" if t == "ink" else f'style="fill:var({TOKEN[t]},{HEX[t]})"'
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" fill="currentColor">{inner(ops, W, H, paint, "m")}</svg>\n'

def svg_inline(ops, W=24, H=24, size=None, cls="ic-svg", mono=False, label=None):
    def paint(t):
        return "" if (mono or t == "ink") else f'style="fill:var({TOKEN[t]})"'
    st = f' style="--s:{size}px"' if size else ""
    aria = f' role="img" aria-label="{label}"' if label else ' aria-hidden="true"'
    wide = " ic-wide" if W != H else ""
    return f'<svg class="{cls}{wide}" viewBox="0 0 {W} {H}"{st}{aria} fill="currentColor">{inner(ops, W, H, paint)}</svg>'

def mask_uri(ops, W=24, H=24, tones=None):
    def paint(t):
        return 'fill="#000"' if (tones is None or t in tones) else None
    s = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}">{inner(ops, W, H, paint, "q")}</svg>'
    s = s.replace('"', "'")
    for a, b in (("%", "%25"), ("#", "%23"), ("<", "%3C"), (">", "%3E")):
        s = s.replace(a, b)
    return f'url("data:image/svg+xml,{s}")'

# ================================================================== the signs (fixed meanings, in colour)
SKY = [9, 18, 12, 15, 6]          # five columns, heights in steps of 3: a voice, not a chart (never rising in a run)

def need_parts(big):
    """the warning triangle: an ink triangle, the yellow one standing on it, the mark."""
    if big:
        outer = tri((12, 1), (23.5, 22), (0.5, 22), 2)      # wider than the live area: a triangle needs it to weigh as much
        edge = 1.5
        mark = [block(10.5, 9, 3, 5.5, 0.5), dot(12, 18, 3)]
    else:                                                    # every straight edge on a whole pixel
        outer = tri((8, 1), (16, 15), (0, 15), 1.5)
        edge = 1
        mark = [block(7, 6, 2, 4, 0.5), block(7, 11, 2, 2, 0.5)]
    return outer, outer.grown(-edge), mark

def sign(name, colour=True, small=False):
    """each sign as pieces. colour=False is the one colour drawing; small=True the 16 px drawing."""
    T = (lambda t: t) if colour else (lambda t: "ink")
    if not small:
        if name == "rec":   return draw(add(disc(12, 12, 16), T("red")))
        if name == "stop":  return draw(add(block(5, 5, 14, 14), T("red")))
        if name == "done":  return draw(add(disc(12, 12, 16), T("green")), cut(tick(5, 9.5, 3, 12, 12, -0.25, 0.5)))
        if name == "sky":   return draw(add([block(1 + 6 * i, 21 - h, 4, h) for i, h in enumerate(SKY)], T("red")))
        if name == "dots":  return draw(add([disc(6 + 9 * i, 18, 6) for i in range(3)], T("blue")))
        if name == "need":
            o, i, m = need_parts(True)
            return draw(add(o, "edge"), add(i, "yellow"), add(m, "mark")) if colour else draw(add(o, "ink"), cut(m))
    else:
        if name == "rec":   return draw(add(disc(8, 8, 12), T("red")))
        if name == "stop":  return draw(add(block(3, 3, 10, 10, 1.5), T("red")))
        if name == "done":  return draw(add(disc(8, 8, 12), T("green")), cut(TICK16))
        if name == "sky":   return draw(add([block(4 * i, 14 - h * 2 // 3, 3, h * 2 // 3, 0.5) for i, h in enumerate(SKY)], T("red")))
        if name == "dots":  return draw(add([disc(4 + 6 * i, 12, 4) for i in range(3)], T("blue")))
        if name == "need":
            o, i, m = need_parts(False)
            return draw(add(o, "edge"), add(i, "yellow"), add(m, "mark")) if colour else draw(add(o, "ink"), cut(m))
    raise KeyError(name)

# the 16 px tick: every corner on a whole pixel, so each slope is half a pixel grey on both sides, never a smear
TICK16 = Poly([(4, 6), (7, 9), (12, 4), (12, 7), (7, 12), (4, 9)], 0)

WIDE = {"sky", "dots"}
SIGNS = [  # class, name on the page, what it means
    ("rec", "record", "Your voice starts here."),
    ("stop", "stop", "Press to finish the take."),
    ("sky", "listening", "The app hears you."),
    ("dots", "writing", "Your words are on the way."),
    ("done", "done", "The words are in place."),
    ("need", "needs you", "Something stopped. Look here."),
]

# ================================================================== the tools (one colour, currentColor)
def T_search():
    c = 9.5
    return draw(add(ring(c, c, 14, 3)), add(turned_block(c + 7.78, c + 7.78, 10, 3, 45)))

def T_copy():
    return draw(add(block(4, 3, 11, 13)), add(block(9, 8, 11, 13), gap=2))

def T_paste():
    return draw(add(block(5, 5, 14, 17)), add(block(10, 2, 4, 4), gap=2))

def T_share():
    tray = Poly([(4, 11), (7, 11), (7, 19), (17, 19), (17, 11), (20, 11), (20, 22), (4, 22)], [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 2, 2])
    return draw(add(tray), add(block(10.5, 7, 3, 10)), add(tri((12, 2), (18, 9), (6, 9))))

def T_delete():
    return draw(add(block(4, 5, 16, 3)), add(block(9, 2, 6, 4)), add(block(6, 10, 12, 12)))

def T_more():
    return draw(add([disc(12, 6, 4), disc(12, 12, 4), disc(12, 18, 4)]))

def T_close():
    return draw(add([turned_block(12, 12, 19, 3, 45), turned_block(12, 12, 19, 3, -45)]))

def T_back():   # the head 11 wide and 18 tall, the shaft 5: an arrow that weighs what the family weighs
    return draw(add(tri((2, 12), (13, 3), (13, 21), 1.5)), add(block(12, 9.5, 10, 5)))

def T_forward():
    return draw(add(tri((22, 12), (11, 21), (11, 3), 1.5)), add(block(2, 9.5, 10, 5)))

def T_open():
    return draw(add(tri((4, 9), (20, 9), (12, 17))))

def T_play():   # centred by its weight: the point reaches the right edge, the centroid sits on 12
    return draw(add(tri((7, 2.5), (22.5, 12), (7, 21.5), 1.5)))

def T_pause():
    return draw(add([block(6, 3, 4.5, 18, 1), block(13.5, 3, 4.5, 18, 1)]))

def T_settings():
    return draw(add([turned_block(12, 12, 4, 20, a) for a in (0, 60, 120)]), add(disc(12, 12, 14)), cut(disc(12, 12, 6)))

def T_microphone():
    return draw(add(block(8, 2, 8, 10, 4)), add(Arc(12, 8, 9, 6, 0, 180)), add(block(10.5, 16, 3, 4)), add(block(7, 19, 10, 3)))

def T_sound():
    return draw(add([block(3, 9, 5, 6), tri((14, 4), (14, 20), (4, 12))]), add(Arc(10, 12, 11, 8, -40, 40)))

def T_key():   # a keyboard: four keys, three keys half a key along, and the space bar
    keys = [block(5 + 4 * i, 7, 2, 2, 0.5) for i in range(4)] + [block(7 + 4 * i, 11, 2, 2, 0.5) for i in range(3)]
    return draw(add(block(2, 5, 20, 14)), cut(keys), cut(block(7, 15, 10, 2, 0.5)))

def T_words():   # spine, cover and the ribbon
    ribbon = Poly([(13, 0), (16, 0), (16, 11), (14.5, 9.5), (13, 11)], [0, 0, 0.5, 0.5, 0.5])
    return draw(add(block(5, 2, 14, 20)), cut(block(8, 0, 2, 24, 0)), cut(ribbon))

def T_snippets():   # two quote marks; each tail 3 units at the root and ends in a 1 unit flat, so it survives 16 px
    def mark(cx, cy=9.75):
        tail = Poly([(cx + 4, cy), (cx + 1, cy), (cx - 2.5, cy + 11.5), (cx - 1.5, cy + 11.5)], [0, 0, 0.5, 0.5])
        return [disc(cx, cy, 8), tail]
    return draw(add(mark(7)), add(mark(17)))

def T_history():
    hands = Poly([(10.5, 7), (13.5, 7), (13.5, 10.5), (16, 10.5), (16, 13.5), (10.5, 13.5)], [0.5, 0.5, 0, 0.5, 0.5, 0.5])
    return draw(add(ring(12, 12, 20, 3)), add(hands))

def T_meeting():
    a = [block(2, 3, 12, 9), tri((4, 11), (8, 11), (4, 15.5), [0.5, 0.5, 0.5])]
    b = [block(10, 9, 12, 9), tri((20, 17), (16, 17), (20, 21.5), [0.5, 0.5, 0.5])]
    return draw(add(a), add(b, gap=2))

def T_screen():
    return draw(add(block(2, 2, 20, 15)), cut(block(5, 5, 14, 9, 0.5)), add(disc(12, 9.5, 5)), add(block(7, 19, 10, 3)))

def T_camera():   # the lens as tall as the body, so it stays a cone at 16 px
    return draw(add(block(2, 6, 12, 12)), add(tri((16, 12), (22, 6), (22, 18), [1, 0.5, 0.5])))

def T_file():
    body = Poly([(5, 2), (11, 2), (11, 10), (19, 10), (19, 22), (5, 22)], [2.5, 0.5, 0.5, 0.5, 2.5, 2.5])
    return draw(add(body), add(tri((13, 2), (19, 8), (13, 8), [0.5, 0.5, 0.5])))

def T_folder():   # the back with its tab, and the front standing clear of it by the gap
    back = Poly([(3, 4), (10, 4), (12, 6.5), (21, 6.5), (21, 12), (3, 12)], [1.5, 0.5, 0.5, 1.5, 0, 0])
    return draw(add(back), add(block(3, 10.5, 18, 9.5), gap=2))

def T_download():
    return draw(add(block(10.5, 2, 3, 9)), add(tri((5, 9), (19, 9), (12, 16))), add(block(3, 19, 18, 3)))

def T_export():   # the page, the shaft cut out through its edge, the head outside it
    return draw(add(block(3, 3, 10, 18)), cut(block(7, 10.5, 8, 3, 0)), add(tri((15, 5), (22, 12), (15, 19), [0.5, 1, 0.5])))

def T_keep():
    return draw(add(block(7, 2, 10, 3)), add(block(9, 4, 6, 8)), add(block(5, 11, 14, 3)), add(tri((10.5, 14), (13.5, 14), (12, 22), [0, 0, 0.5])))

def T_edit():   # a pencil 8 thick: eraser, body and point
    t = 8
    parts = [block(0, -t / 2, 4, t), block(6, -t / 2, 11, t), tri((17, -t / 2), (23.5, 0), (17, t / 2), [0, 0.5, 0])]
    parts = centred([p.turned(135, (0, 0)) for p in parts], 12, 12)
    return draw(add(parts))

def T_device():
    return draw(add(block(4, 4, 16, 11)), add(block(2, 17, 20, 3)))

def T_info():
    return draw(add(ring(12, 12, 20, 3)), add([dot(12, 7.5, 3), block(10.5, 11, 3, 6.5, 0.5)]))

TOOLS = [  # key, name, a note only where the drawing is not the usual one
    ("search", "search", T_search, ""),
    ("copy", "copy", T_copy, ""),
    ("paste", "paste", T_paste, ""),
    ("share", "share", T_share, ""),
    ("delete", "delete", T_delete, "In ink. Red is only your voice."),
    ("more", "more", T_more, "Stands up, so it is never the writing dots."),
    ("close", "close", T_close, ""),
    ("back", "back", T_back, "A solid arrow. A thin chevron fades at 16 px."),
    ("forward", "forward", T_forward, ""),
    ("open", "open", T_open, ""),
    ("play", "play", T_play, ""),
    ("pause", "pause", T_pause, ""),
    ("settings", "settings", T_settings, ""),
    ("microphone", "microphone", T_microphone, ""),
    ("sound", "sound out", T_sound, "One wave. A second one clogs."),
    ("key", "key", T_key, "A keyboard. One cap alone reads as a screen."),
    ("words", "your words", T_words, "A book, because a dictionary is one."),
    ("snippets", "snippets", T_snippets, ""),
    ("history", "history", T_history, ""),
    ("meeting", "meeting", T_meeting, "Two voices, not two heads."),
    ("screen", "screen recording", T_screen, ""),
    ("camera", "camera", T_camera, "A film camera, because it moves."),
    ("file", "file", T_file, ""),
    ("folder", "folder", T_folder, ""),
    ("download", "download", T_download, ""),
    ("export", "export", T_export, "The arrow leaves the page."),
    ("keep", "keep", T_keep, ""),
    ("edit", "edit", T_edit, ""),
    ("device", "on this device", T_device, "The computer itself. No cloud to cross out."),
    ("info", "info", T_info, ""),
]

# 16 px drawings, one unit = one pixel, for the tools that clog when the 24 drawing is shrunk
def S_copy():
    return draw(add(block(2, 1, 8, 10, 1)), add(block(6, 5, 8, 10, 1), gap=1))

def S_paste():
    return draw(add(block(3, 3, 10, 12, 1.5)), add(block(6, 1, 4, 3, 0.5), gap=1))

def S_key():   # two rows of four, the second one pixel along, and the space bar
    keys = [block(2 + 3 * i, 5, 2, 2, 0) for i in range(4)] + [block(3 + 3 * i, 8, 2, 2, 0) for i in range(4)]
    return draw(add(block(1, 3, 14, 12, 1.5)), cut(keys), cut(block(4, 11, 8, 2, 0)))

def S_info():
    return draw(add(ring(8, 8, 14, 2)), add([block(7, 4, 2, 2, 0.5), block(7, 7, 2, 5, 0.5)]))

def S_words():   # the cover alone: at 16 the spine cut leaves a barcode
    ribbon = Poly([(9, 0), (12, 0), (12, 7), (10.5, 5.5), (9, 7)], [0, 0, 0, 0, 0])
    return draw(add(block(2, 1, 12, 14, 1)), cut(ribbon))

def S_export():
    return draw(add(block(1, 1, 8, 14, 1)), cut(block(4, 7, 6, 2, 0)), add(tri((11, 3), (15.5, 8), (11, 13), [0, 0.75, 0])))

def S_camera():
    return draw(add(block(1, 4, 8, 8, 1)), add(tri((11, 8), (15, 4), (15, 12), [0.5, 0, 0])))

def S_meeting():   # side by side, the tails pointing out: a conversation, not a stack of pages
    a = [block(1, 1, 9, 7, [1, 1, 1, 0]), tri((1, 8), (4, 8), (1, 11), [0, 0, 0])]
    b = [block(7, 5, 8, 7, [1, 1, 0, 1]), tri((15, 12), (12, 12), (15, 15), [0, 0, 0])]
    return draw(add(a), add(b, gap=1))

def S_snippets():
    def mark(cx):
        return [disc(cx, 6, 6), Poly([(cx + 3, 6), (cx, 6), (cx - 2, 13), (cx, 13)], [0, 0, 0, 0])]
    return draw(add(mark(4)), add(mark(12)))

TOOLS16 = {"copy": S_copy, "paste": S_paste, "key": S_key, "info": S_info, "words": S_words,
           "export": S_export, "camera": S_camera, "meeting": S_meeting, "snippets": S_snippets}

# ================================================================== outputs
def write_svgs():
    out = HERE / "svg"; out.mkdir(exist_ok=True)
    for f in out.glob("*.svg"): f.unlink()
    for key, *_ in SIGNS:
        W = 30 if key in WIDE else 24
        (out / f"{key}.svg").write_text(svg_file(sign(key), W))
        (out / f"{key}-mono.svg").write_text(svg_file(sign(key, False), W))
        (out / f"{key}-16.svg").write_text(svg_file(sign(key, small=True), W * 2 // 3, 16))
    for key, name, fn, why in TOOLS:
        (out / f"{key}.svg").write_text(svg_file(fn()))
        if key in TOOLS16: (out / f"{key}-16.svg").write_text(svg_file(TOOLS16[key](), 16, 16))

LAYER = ["", "::before", "::after"]

def write_css():
    L = ["/* Bauspiel signs and icons. Written by icons/make.py from the block kit: change the drawings there, not here.",
         "   The sign classes (.sg.*) keep their names so every page picks up these drawings; --s is the height.",
         "   .ic-mono draws a sign in one colour (currentColor). .ic-16 swaps in the 16 px drawing. */", ""]
    sel = ", ".join(f".sg.{k}" for k, *_ in SIGNS)
    # signs: reset what other classes of the same name bring (.rec is the record button, .sky the live row)
    L.append(f"{sel} {{ display: inline-block; width: var(--s); height: var(--s);"
             " margin: 0; padding: 0; border: 0; border-radius: 0; box-shadow: none; transform: none; transition: none; cursor: inherit; gap: 0;"
             " vertical-align: middle; min-width: 0; -webkit-mask: none; mask: none; }")
    L.append(".sg.sky, .sg.dots { width: calc(var(--s) * 1.25); }")
    L.append(".sg.done::after, .sg.need::before, .sg.need::after { content: none; background: none; -webkit-mask: none; mask: none; }")
    L.append(".sg.rec:hover, .sg.rec:active { transform: none; box-shadow: none; }")
    def maskdecl(uri):
        return f"-webkit-mask: {uri} center / 100% 100% no-repeat; mask: {uri} center / 100% 100% no-repeat;"
    for key, *_ in SIGNS:
        W = 30 if key in WIDE else 24
        ops, ops16 = sign(key), sign(key, small=True)
        tones = []
        for o in ops:
            if o[0] == "add" and o[2] not in tones: tones.append(o[2])
        for li, t in enumerate(tones):
            s = f".sg.{key}{LAYER[li]}"
            colour = "currentColor" if t == "ink" else f"var({TOKEN[t]})"
            extra = ' content: ""; position: absolute; inset: 0;' if li else ""
            L.append(f"{s} {{{extra} background: {colour}; {maskdecl(mask_uri(ops, W, 24, {t}))} }}")
            L.append(f".ic-16{s} {{ -webkit-mask-image: {mask_uri(ops16, W * 2 // 3, 16, {t})}; mask-image: {mask_uri(ops16, W * 2 // 3, 16, {t})}; }}")
        mono, mono16 = sign(key, False), sign(key, False, True)
        L.append(f".ic-mono.sg.{key} {{ background: currentColor; {maskdecl(mask_uri(mono, W, 24))} }}")
        L.append(f".ic-mono.ic-16.sg.{key} {{ -webkit-mask-image: {mask_uri(mono16, W * 2 // 3, 16)}; mask-image: {mask_uri(mono16, W * 2 // 3, 16)}; }}")
        if len(tones) > 1:
            L.append(f".ic-mono.sg.{key}::before, .ic-mono.sg.{key}::after {{ content: none; }}")
    L.append("")
    # tools
    names = ", ".join(f".ic-{k}" for k, *_ in TOOLS)
    L.append(f"{names} {{ --s: 24px; display: inline-block; width: var(--s); height: var(--s); flex: none; vertical-align: middle; background: currentColor; }}")
    for key, name, fn, why in TOOLS:
        L.append(f".ic-{key} {{ {maskdecl(mask_uri(fn()))} }}")
        if key in TOOLS16:
            u = mask_uri(TOOLS16[key](), 16, 16)
            L.append(f".ic-16.ic-{key} {{ -webkit-mask-image: {u}; mask-image: {u}; }}")
    L.append("")
    L.append(PAGE_CSS.strip())
    (ROOT / "css" / "icons.css").write_text("\n".join(L) + "\n")

PAGE_CSS = """
/* ---------- the section on the showcase page ---------- */
.ic-svg { display: block; width: var(--s, 24px); height: var(--s, 24px); flex: none; }
.ic-svg.ic-wide { width: calc(var(--s, 24px) * 1.25); }

.ic-anat { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 32px; align-items: start; }
.ic-fig { margin: 0; display: grid; gap: 12px; align-content: start; }
.ic-fig .lab, .ic-kit .lab { margin: 0; }
.ic-grid { display: block; width: 100%; max-width: 240px; height: auto; aspect-ratio: 1; }
.ic-grid .m { fill: var(--soft); } .ic-grid .l { fill: var(--page); }
.ic-grid .u { fill: none; stroke: var(--soft-2); stroke-width: 1px; vector-effect: non-scaling-stroke; }
.ic-grid .k { fill: none; stroke: var(--edge); stroke-width: 1.5px; vector-effect: non-scaling-stroke; }
.ic-grid .p { fill: var(--ink); }
.ic-fig figcaption { max-width: 240px; }
.ic-kit { display: grid; gap: 12px; align-content: start; }
.ic-kit ul { list-style: none; margin: 0; padding: 0; display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 20px 12px; max-width: 320px; }
.ic-kit li { display: grid; gap: 8px; font: 700 13px/18px var(--face); color: var(--ink); }
@media (min-width: 861px) { #icons .rules { grid-template-columns: repeat(4, minmax(0, 1fr)); } }

.ic-signs { display: grid; grid-template-columns: repeat(6, minmax(0, 1fr)); gap: 40px 24px; }
.ic-sign { margin: 0; display: grid; gap: 16px; align-content: start; }
.ic-stage { height: 104px; display: flex; align-items: center; }
.ic-sign figcaption b, .ic-tool b { display: block; font: 700 17px/22px var(--face); color: var(--ink); }
.ic-sign figcaption span { display: block; font: 400 15px/20px var(--text); color: var(--grey); margin-top: 2px; }
.ic-one { display: flex; flex-wrap: wrap; align-items: center; gap: 18px 30px; margin-top: 44px; padding: 22px 0; border-top: 1px solid var(--soft-3); border-bottom: 1px solid var(--soft-3); }
.ic-one .lab { margin: 0 12px 0 0; width: 96px; }

.ic-pair { display: flex; flex-wrap: wrap; gap: 16px 40px; align-items: center; margin-top: 40px; }
.ic-pair > div { display: flex; align-items: center; gap: 12px; }
.ic-pair .ibtn { cursor: default; }
.ic-pair .note { color: var(--ink); }

.ic-tools { display: grid; grid-template-columns: repeat(5, minmax(0, 1fr)); gap: 30px 24px; }
.ic-tool { display: grid; grid-template-columns: 32px minmax(0, 1fr); gap: 14px; align-items: start; align-content: start; margin: 0; }
.ic-tool b { font-size: 15px; line-height: 20px; margin-top: 6px; }
.ic-tool span { display: block; font: 400 13px/18px var(--text); color: var(--grey); margin-top: 2px; }
.ic-drop { margin-top: 40px; }
.ic-drop b, .ic-plat b { font: 700 15px/20px var(--face); color: var(--ink); margin-right: .3em; }

.ic-band { display: grid; grid-template-columns: repeat(9, auto); justify-content: space-between; gap: 24px 12px; padding: 26px 24px;
  border-radius: var(--r-box); box-shadow: inset 0 0 0 1px var(--soft-3); }
.ic-band.ink { background: var(--ink); color: var(--page); box-shadow: none; margin-top: 12px; }
.ic-lad { display: flex; align-items: center; gap: 6px; }
.ic-plat { margin-top: 40px; }

@media (max-width: 860px) {
  .ic-anat { grid-template-columns: 1fr 1fr; gap: 28px 18px; } .ic-kit { grid-column: 1 / -1; } .ic-kit ul { max-width: none; }
  .ic-signs { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 36px 20px; }
  .ic-stage { height: 80px; } .ic-stage .ic-svg { --s: 64px !important; }
  .ic-one { gap: 16px 20px; } .ic-one .lab { width: 100%; } .ic-one .ic-svg { --s: 32px !important; }
  .ic-tools { grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 24px 16px; }
  .ic-band { grid-template-columns: repeat(2, auto); gap: 18px 10px; padding: 20px 14px; } .ic-lad { gap: 5px; }
}
"""

def grid_svg(ops=None, keylines=True):
    u = "".join(f"M{i} 0V24M0 {i}H24" for i in range(1, 24))
    k = ('<circle class="k" cx="12" cy="12" r="10"/><rect class="k" x="3" y="3" width="18" height="18" rx="3"/>') if keylines else ""
    p = f'<g class="p">{inner(ops, 24, 24, lambda t: "")}</g>' if ops else ""
    return (f'<svg class="ic-grid" viewBox="-0.25 -0.25 24.5 24.5" aria-hidden="true"><rect class="m" width="24" height="24"/>'
            f'<rect class="l" x="2" y="2" width="20" height="20"/><path class="u" d="{u}"/>{p}{k}</svg>')

KIT = [("block", [block(3, 3, 18, 18)]), ("disc", [disc(12, 12, 20)]), ("ring", [ring(12, 12, 20, 3)]),
       ("triangle", [tri((12, 2), (22, 20), (2, 20))]), ("half", [half(12, 17, 20, 180)]), ("quarter", [quarter(4, 20, 16, 270)]),
       ("bar", [bar(2, 10.5, 20, 3)]), ("dot", [dot(12, 12, 6)])]

RULES = [("solid shapes only", "A gap does the drawing."),
         ("parts 3 units thick, gaps 2", "So both survive 16 pixels."),
         ("the same grey when you squint", "A solid disc becomes a ring to weigh the same."),
         ("16 pixels is its own drawing", "Wherever the 24 drawing clogs.")]

SIGN_KEYS = [k for k, *_ in SIGNS]
FAMILY = SIGN_KEYS + [k for k, *_ in TOOLS]

def ladder(key):
    """one icon at 32, 24, 20 and 16, the 16 being its own drawing where it has one"""
    out = []
    if key in SIGN_KEYS:
        W = 30 if key in WIDE else 24
        for z in (32, 24, 20): out.append(svg_inline(sign(key, False), W, 24, z, mono=True))
        out.append(svg_inline(sign(key, False, True), W * 2 // 3, 16, 16, mono=True))
    else:
        fn = dict((k, f) for k, n, f, w in TOOLS)[key]
        for z in (32, 24, 20): out.append(svg_inline(fn(), 24, 24, z))
        out.append(svg_inline(TOOLS16[key](), 16, 16, 16) if key in TOOLS16 else svg_inline(fn(), 24, 24, 16))
    return f'<div class="ic-lad">{"".join(out)}</div>'

def write_part():
    H = ['<section id="icons">', "<h2>signs and icons</h2>",
         '<p class="why">The signs you already know, cut from one box of blocks: six carry a meaning in colour, and the tools are ink.</p>']
    # anatomy: the grid with its keylines, one tool on the grid, the kit
    kit = "".join(f'<li>{svg_inline(draw(add(sh)), size=40)}{name}</li>' for name, sh in KIT)
    H.append('<div class="ic-anat">'
             f'<figure class="ic-fig"><p class="lab">the grid</p>{grid_svg()}<figcaption>Circle 20, square 18; solids smaller, to weigh the same: disc 16, square 14.</figcaption></figure>'
             f'<figure class="ic-fig"><p class="lab">a tool on it</p>{grid_svg(T_microphone(), False)}<figcaption>The microphone: four pieces of the kit.</figcaption></figure>'
             f'<div class="ic-kit"><p class="lab">the kit</p><ul>{kit}</ul></div></div>')
    H.append('<ul class="rules">' + "".join(f"<li><b>{a}</b> {b}</li>" for a, b in RULES) + "</ul>")
    # the signs, large, then in one colour
    H.append("<h3>signs</h3>")
    H.append('<p class="note" style="margin-bottom:32px">A fixed meaning each. Only record and stop are ever buttons.</p>')
    H.append('<div class="ic-signs">')
    for key, name, meaning in SIGNS:
        W = 30 if key in WIDE else 24
        H.append(f'<figure class="ic-sign"><div class="ic-stage">{svg_inline(sign(key), W, 24, 88, label=name)}</div>'
                 f'<figcaption><b>{name}</b><span>{meaning}</span></figcaption></figure>')
    H.append("</div>")
    one = "".join(svg_inline(sign(k, False), 30 if k in WIDE else 24, 24, 40, mono=True) for k in SIGN_KEYS)
    H.append(f'<div class="ic-one"><p class="lab">in one colour</p>{one}</div>')
    # writing and more
    H.append('<div class="ic-pair">'
             f'<div>{svg_inline(sign("dots"), 30, 24, 24)}<span class="t-label">writing</span></div>'
             f'<div><span class="ibtn" role="img" aria-label="more">{svg_inline(T_more())}</span><span class="t-cap">more</span></div>'
             '<p class="note">Writing lies down, more stands up.</p></div>')
    # the tools
    H.append("<h3>tools</h3>")
    H.append('<div class="ic-tools">')
    for key, name, fn, why in TOOLS:
        note = f"<span>{why}</span>" if why else ""
        H.append(f'<p class="ic-tool">{svg_inline(fn(), size=32)}<span><b>{name}</b>{note}</span></p>')
    H.append("</div>")
    H.append('<p class="note ic-drop"><b>hands-free</b>No icon: the word wins. While a hands-free take runs, the capsule shows the red stop sign beside the key that ends it.</p>')
    # the whole family at four sizes
    H.append("<h3>the whole family</h3>")
    H.append('<p class="lab">32, 24, 20 and 16 pixels</p>')
    for cls in ("ic-band", "ic-band ink"):
        H.append(f'<div class="{cls}">' + "".join(ladder(k) for k in FAMILY) + "</div>")
    H.append('<p class="note ic-plat"><b>on each platform</b>iPhone and Mac keep the system’s own search, copy, share and delete. '
             'Everything else is ours everywhere, more included.</p>')
    H.append("</section>")
    (ROOT / "parts" / "20-icons.html").write_text("\n".join(H) + "\n")

def write_review():
    """icons/review.html: my own bench, not part of the page. The ladders on page and on ink, then the css classes."""
    col = "".join(f'<div class=lad>{svg_inline(sign(k), 30 if k in WIDE else 24, 24, 32)}{svg_inline(sign(k, small=True), 20 if k in WIDE else 16, 16, 16)}</div>' for k in SIGN_KEYS)
    bands = "".join(f'<div class="{cls}">' + "".join(ladder(k) for k in FAMILY) + "</div>" for cls in ("ic-band", "ic-band ink"))
    css_signs = "".join(f'<i class="sg {k}" style="--s:{z}px"></i>' for z in (48, 24) for k in SIGN_KEYS)
    css_mono = "".join(f'<i class="sg {k} ic-mono" style="--s:24px"></i>' for k in SIGN_KEYS) + "".join(f'<i class="sg {k} ic-16" style="--s:16px"></i>' for k in SIGN_KEYS)
    css_tools = "".join(f'<i class="ic-{k}" style="--s:{z}px"></i>' for z in (24, 16) for k, *_ in TOOLS) + "".join(f'<i class="ic-{k} ic-16" style="--s:16px"></i>' for k in TOOLS16)
    page = f"""<!doctype html><meta charset=utf-8><title>icons bench</title>
<link rel=stylesheet href="../system.css"><link rel=stylesheet href="../page.css"><link rel=stylesheet href="../css/icons.css">
<style>body{{padding:16px;max-width:1240px}} .row{{display:flex;flex-wrap:wrap;gap:10px;align-items:center;margin:14px 0}} .lad{{display:flex;gap:6px;align-items:center}}</style>
<script>const T=new URLSearchParams(location.search).get('theme');if(T)document.documentElement.dataset.theme=T;</script>
<div class=row>{col}</div>{bands}<div class=row>{css_signs}</div><div class=row>{css_mono}</div><div class=row>{css_tools}</div>"""
    (HERE / "review.html").write_text(page)

if __name__ == "__main__":
    write_svgs(); write_css(); write_part(); write_review()
    print("icons:", len(SIGNS), "signs,", len(TOOLS), "tools")
