"""The line hand's kit. Every drawing sits on a 16 unit canvas and one unit is one pixel at 16: the line is 2 units,
so it is 2 px at 16, 3 px at 24 and 4 px at 32, always whole pixels. Centre lines sit on whole units.

A drawing is a list of elements:
    ("line", d, w, cap)   a stroked path (centre line d), w units thick, cap butt, round or square
    ("fill", d)           a solid shape
    ("cut", d, w)         clears what was drawn before it: w = 0 a solid shape, otherwise a stroked path w thick
"""
import math
from shapes import f, rrect, circle, sector

W = 2.0   # the line


def P(pts, closed=False, r=0.0):
    """centre line through points, corners rounded by r (0 = the join does the rounding)"""
    n = len(pts)
    if r <= 0:
        return "M" + "L".join(f"{f(x)} {f(y)}" for x, y in pts) + ("Z" if closed else "")
    out = []
    idx = range(n) if closed else range(1, n - 1)
    cs = {}
    for i in idx:
        a, b, c = pts[i - 1], pts[i], pts[(i + 1) % n]
        v1 = (a[0] - b[0], a[1] - b[1]); v2 = (c[0] - b[0], c[1] - b[1])
        l1, l2 = math.hypot(*v1), math.hypot(*v2)
        u1, u2 = (v1[0] / l1, v1[1] / l1), (v2[0] / l2, v2[1] / l2)
        ang = math.acos(max(-1, min(1, u1[0] * u2[0] + u1[1] * u2[1])))
        t = min(r / math.tan(ang / 2), l1 / 2, l2 / 2); rr = t * math.tan(ang / 2)
        z = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
        cs[i] = ((b[0] + u1[0] * t, b[1] + u1[1] * t), (b[0] + u2[0] * t, b[1] + u2[1] * t), rr, 1 if z > 0 else 0)
    if closed:
        first = True
        for i in range(n):
            a, b, rr, sw = cs[i]
            out.append(("M" if first else "L") + f"{f(a[0])} {f(a[1])}A{f(rr)} {f(rr)} 0 0 {sw} {f(b[0])} {f(b[1])}"); first = False
        return "".join(out) + "Z"
    out.append(f"M{f(pts[0][0])} {f(pts[0][1])}")
    for i in range(1, n - 1):
        a, b, rr, sw = cs[i]
        out.append(f"L{f(a[0])} {f(a[1])}A{f(rr)} {f(rr)} 0 0 {sw} {f(b[0])} {f(b[1])}")
    out.append(f"L{f(pts[-1][0])} {f(pts[-1][1])}")
    return "".join(out)


def arc(cx, cy, r, a0, a1):
    """centre line arc, clockwise on screen from a0 to a1 (0 = right, 90 = down)"""
    big = 1 if (a1 - a0) > 180 else 0
    x0, y0 = cx + r * math.cos(math.radians(a0)), cy + r * math.sin(math.radians(a0))
    x1, y1 = cx + r * math.cos(math.radians(a1)), cy + r * math.sin(math.radians(a1))
    return f"M{f(x0)} {f(y0)}A{f(r)} {f(r)} 0 {big} 1 {f(x1)} {f(y1)}"


def line(d, w=W, cap="butt"): return ("line", d, w, cap)
def seg(x0, y0, x1, y1, w=W, cap="butt"): return ("line", f"M{f(x0)} {f(y0)}L{f(x1)} {f(y1)}", w, cap)
def box(x0, y0, x1, y1, r=1.0, w=W): return ("line", rrect(x0, y0, x1, y1, r), w, "butt")
def ring(cx, cy, r, w=W): return ("line", circle(cx, cy, r), w, "butt")
def fill(d): return ("fill", d)
def block(x0, y0, x1, y1, r=0.5): return ("fill", rrect(x0, y0, x1, y1, r))
def disc(cx, cy, r): return ("fill", circle(cx, cy, r))
def cut(d, w=0): return ("cut", d, w)


_uid = [0]


def _el(e, colour):
    if e[0] == "fill":
        return f'<path d="{e[1]}" fill="{colour}"/>'
    _, d, w, cap = e
    return f'<path d="{d}" fill="none" stroke="{colour}" stroke-width="{f(w)}" stroke-linecap="{cap}" stroke-linejoin="round"/>'


def body(els, colour="currentColor", size=16):
    """svg markup for a drawing; cuts clear everything before them"""
    defs, out, cuts = [], "", []

    def flush():
        nonlocal out
        if cuts and out:
            _uid[0] += 1; mid = f"lk{_uid[0]}"
            ck = "".join(f'<path d="{d}" fill="#000"/>' if w == 0 else
                         f'<path d="{d}" fill="none" stroke="#000" stroke-width="{f(w)}" stroke-linejoin="round"/>' for d, w in cuts)
            defs.append(f'<mask id="{mid}" maskUnits="userSpaceOnUse" x="-2" y="-2" width="{size + 4}" height="{size + 4}">'
                        f'<rect x="-2" y="-2" width="{size + 4}" height="{size + 4}" fill="#fff"/>{ck}</mask>')
            out = f'<g mask="url(#{mid})">{out}</g>'
        cuts.clear()
    for e in els:
        if e[0] == "cut":
            cuts.append((e[1], e[2])); continue
        flush()
        out += _el(e, colour)
    flush()
    return ("<defs>" + "".join(defs) + "</defs>" if defs else "") + out


def svg(els, px=16, colour="currentColor", size=16, cls=""):
    c = f' class="{cls}"' if cls else ""
    return f'<svg{c} viewBox="0 0 {size} {size}" width="{px}" height="{px}" aria-hidden="true">{body(els, colour, size)}</svg>'
