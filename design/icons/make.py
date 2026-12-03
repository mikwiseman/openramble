#!/usr/bin/env python3
"""Bauspiel's signs and tools, drawn once and written for every app.

    python3 design/icons/make.py

The drawings are research/design-system-2026-12/v2/icons/make.py's, kept
line for line: every icon on a 24 unit canvas (the wide signs on 30 by 24),
put together from at most four kit pieces, with a drawing of its own on a 16
unit canvas wherever the 24 one clogs at 16 px. Change a drawing here and run
this; it rewrites

  apps/macos/OpenRamble/Assets.xcassets/Bauspiel/   vector image sets
  apps/ios/OpenRamble/Assets.xcassets/Bauspiel/     the same
  apps/desktop/ui/icons/*.svg                       for the desktop UI

with these names, each also at 16 pt as <name>-16:

  ic-<tool>        one colour, a template image (it takes the text colour)
  sg-<sign>        a sign in its colours, with dark and Increase Contrast
                   versions, colours from design/tokens.json
  sg-<sign>-mono   the sign in one colour, a template image

A cut never uses an SVG mask or an even-odd rule: the system's SVG renderer
draws a mask blurred and ignores clip-rule, so each cut is a clip of its own
(the canvas wound one way, the cut shape the other) and a ring's hole is
wound against its rim. Browsers draw the same thing. Plain Python.
"""
import json, math, pathlib, shutil

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent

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
    def circle(cx, cy, r, sweep=0):
        return (f"M{num(cx - r)} {num(cy)}A{num(r)} {num(r)} 0 1 {sweep} {num(cx + r)} {num(cy)}"
                f"A{num(r)} {num(r)} 0 1 {sweep} {num(cx - r)} {num(cy)}Z")
    def d(s):   # the hole wound against the rim, so it is a hole under either fill rule
        return Disc.circle(s.cx, s.cy, s.r) + (Disc.circle(s.cx, s.cy, s.hole, 1) if s.hole else "")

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


# ------------------------------------------------------------------ svg
def paths(shapes, fill):
    return "".join(f'<path d="{s.d()}"' + (f' fill-rule="{s.rule}"' if s.rule else "") + (f" {fill}" if fill else "") + "/>" for s in shapes)

def clockwise(shape):
    """which way the outline runs on the screen (y down)"""
    if isinstance(shape, Poly): return shape.area() > 0
    if isinstance(shape, Disc) and not shape.hole: return False      # Disc.circle runs against the clock
    raise ValueError("a cut is a block, a bar, a triangle or a disc")

def inner(ops, W, H, paint, ids):
    """svg markup for the pieces; paint(tone) gives a piece's fill attribute. A cut takes its shapes away from
    everything laid before it: each shape is a clip of its own, the canvas wound against the shape."""
    defs, body, cuts = [], "", []
    def flush():
        nonlocal body
        for c in (cuts if body else []):
            cid = f"{ids}-{len(defs) + 1}"
            canvas = (f"M-4 -4V{H + 4}H{W + 4}V-4Z" if clockwise(c) else f"M-4 -4H{W + 4}V{H + 4}H-4Z")
            defs.append(f'<clipPath id="{cid}"><path d="{canvas}{c.d()}"/></clipPath>')
            body = f'<g clip-path="url(#{cid})">{body}</g>'
        cuts.clear()
    for op in ops:
        if op[0] == "cut": cuts.extend(op[1]); continue
        flush()
        body += paths(op[1], paint(op[2]))
    flush()
    return ("<defs>" + "".join(defs) + "</defs>" if defs else "") + body

def svg(ops, W, H, size, paint, ids, root=""):
    """a drawing on a W by H canvas, size points tall"""
    w = num(W * size / H)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{w}" height="{size}"{root}>'
            f"{inner(ops, W, H, paint, ids)}</svg>\n")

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
TOKENS = json.loads((ROOT / "design/tokens.json").read_text())["colour"]
TONE = {"red": "red", "blue": "blue", "green": "green", "yellow": "yellow",
        "edge": "yellowEdge", "mark": "onYellow", "ink": "ink"}
CSS = {"red": "--red", "blue": "--blue", "green": "--green", "yellow": "--yellow",
       "edge": "--yellow-edge", "mark": "--on-yellow"}
# asset catalog appearances, and where a token gives no value for one, the one it falls back to
LOOKS = {"light": ([], None),
         "dark": ([("luminosity", "dark")], None),
         "lightContrast": ([("contrast", "high")], "light"),
         "darkContrast": ([("luminosity", "dark"), ("contrast", "high")], "dark")}
SUFFIX = {"light": "", "dark": "-dark", "lightContrast": "-contrast", "darkContrast": "-dark-contrast"}
CATALOGS = [ROOT / "apps/macos/OpenRamble/Assets.xcassets", ROOT / "apps/ios/OpenRamble/Assets.xcassets"]
DESKTOP = ROOT / "apps/desktop/ui/icons"

def hexes(look):
    def value(token):
        c = TOKENS[token]
        return c.get(look) or c[LOOKS[look][1]]
    return {tone: value(token) for tone, token in TONE.items()}

def drawings():
    """name -> (ops, W, H, size, coloured) for every icon at both sizes"""
    out = {}
    for key, *_ in TOOLS:
        out[f"ic-{key}"] = (globals()[f"T_{key}"](), 24, 24, 24, False)
        out[f"ic-{key}-16"] = (TOOLS16[key](), 16, 16, 16, False) if key in TOOLS16 else (globals()[f"T_{key}"](), 24, 24, 16, False)
    for key, *_ in SIGNS:
        W = 30 if key in WIDE else 24
        out[f"sg-{key}"] = (sign(key), W, 24, 24, True)
        out[f"sg-{key}-16"] = (sign(key, small=True), W * 2 // 3, 16, 16, True)
        out[f"sg-{key}-mono"] = (sign(key, False), W, 24, 24, False)
        out[f"sg-{key}-mono-16"] = (sign(key, False, True), W * 2 // 3, 16, 16, False)
    return out

def write_desktop(icons):
    """inline in a page they take its tokens (dark, Increase Contrast) and its text colour; alone, the light colours"""
    DESKTOP.mkdir(parents=True, exist_ok=True)
    for f in DESKTOP.glob("*.svg"): f.unlink()
    light = hexes("light")
    def paint(t):
        return "" if t == "ink" else f'style="fill:var({CSS[t]},{light[t]})"'
    for name, (ops, W, H, size, _) in icons.items():
        (DESKTOP / f"{name}.svg").write_text(svg(ops, W, H, size, paint, name, ' fill="currentColor"'))

def write_catalog(catalog, icons):
    folder = catalog / "Bauspiel"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    info = {"author": "xcode", "version": 1}
    (folder / "Contents.json").write_text(json.dumps({"info": info}, indent=2) + "\n")
    for name, (ops, W, H, size, coloured) in icons.items():
        out = folder / f"{name}.imageset"; out.mkdir()
        files = {}
        for look in (LOOKS if coloured else ["light"]):
            colours = hexes(look)
            files[look] = svg(ops, W, H, size, lambda t: "" if t == "ink" else f'fill="{colours[t]}"', name)
        if files.get("lightContrast") == files["light"] and files.get("darkContrast") == files.get("dark"):
            files.pop("lightContrast"); files.pop("darkContrast")
        images = []
        for look, text in files.items():
            filename = f"{name}{SUFFIX[look]}.svg"
            (out / filename).write_text(text)
            entry = {"filename": filename, "idiom": "universal"}
            if LOOKS[look][0]:
                entry = {"appearances": [{"appearance": a, "value": v} for a, v in LOOKS[look][0]], **entry}
            images.append(entry)
        contents = {"images": images, "info": info,
                    "properties": {"preserves-vector-representation": True,
                                   "template-rendering-intent": "original" if coloured else "template"}}
        (out / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")

def main():
    icons = drawings()
    write_desktop(icons)
    for catalog in CATALOGS: write_catalog(catalog, icons)
    print(f"wrote {len(icons)} icons to {DESKTOP.relative_to(ROOT)} and "
          + " and ".join(str((c / 'Bauspiel').relative_to(ROOT)) for c in CATALOGS))

if __name__ == "__main__":
    main()
