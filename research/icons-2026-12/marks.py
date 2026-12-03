"""The marks, each as an app icon in every look and as a menu bar and tray picture.

A mark is two roles: voice (what you say, red) and words (what is written, ink). The app icon is designed on a 1024
canvas; the menu bar picture on its own point grid (Mac 18 by 16) and the tray picture on its own pixel grid (16)."""
import math
from shapes import *
from shapes import _arc

C = 512


def rpoly(pts, r):
    """a polygon with every sharp corner rounded by r (nearly straight runs are left alone); r may be one radius
    per point"""
    n = len(pts); segs = []
    radii = r if isinstance(r, (list, tuple)) else [r] * n
    for i in range(n):
        a, b, c = pts[i - 1], pts[i], pts[(i + 1) % n]
        r = radii[i]
        v1 = (a[0] - b[0], a[1] - b[1]); v2 = (c[0] - b[0], c[1] - b[1])
        l1, l2 = math.hypot(*v1), math.hypot(*v2)
        u1, u2 = (v1[0] / l1, v1[1] / l1), (v2[0] / l2, v2[1] / l2)
        ang = math.acos(max(-1, min(1, u1[0] * u2[0] + u1[1] * u2[1])))
        if r <= 0 or ang > math.radians(170):
            segs.append((b, b, 0, 0)); continue
        t = min(r / math.tan(ang / 2), l1 / 2, l2 / 2); rr = t * math.tan(ang / 2)
        z = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
        segs.append(((b[0] + u1[0] * t, b[1] + u1[1] * t), (b[0] + u2[0] * t, b[1] + u2[1] * t), rr, 1 if z > 0 else 0))
    out = ""
    for i, (a, b, rr, sw) in enumerate(segs):
        out += ("M" if i == 0 else "L") + f"{f(a[0])} {f(a[1])}"
        if rr > 0:
            out += f"A{f(rr)} {f(rr)} 0 0 {sw} {f(b[0])} {f(b[1])}"
    return out + "Z"


def half_disc(cx, cy, R, up, r=0, steps=96):
    """half a disc with its flat side on y = cy; up = the round side is above. Sharp corners rounded by r."""
    a0 = math.pi if up else 0.0
    pts = [(cx + R * math.cos(a0 + math.pi * k / steps), cy + R * math.sin(a0 + math.pi * k / steps)) for k in range(steps + 1)]
    return rpoly(pts, r)


# ------------------------------------------------------------------ the disc marks
# A disc, said and written: the left half whole (your voice), the right half cut into three lines (your words).
# Numbers on the 1024 canvas. "disc" is the mark as shipped in 0.51.0, its gaps 40. "open" sets the lines further
# apart (56), so they read as lines of writing and not as slices, and rounds the corners a little more, towards the
# kit's rule. "short" ends the last line early, as a paragraph does. "bubble" gives the open disc a tail.
SPECS = {
    "disc":   dict(R=304, cy=512, seam=40, gap=40, p=12),
    "open":   dict(R=304, cy=512, seam=56, gap=56, p=16),
    "short":  dict(R=304, cy=512, seam=56, gap=56, p=16, short=178),
    "bubble": dict(R=288, cy=476, seam=52, gap=52, p=16, tail=dict(tip=(-242, 370), up=146, low=118, fillet=28, tip_r=14)),
}


def short_slice(cx, cy, R, a, y0, xe, p=0):
    """the last line, ended early: the part of a disc right of x = a, below y0 and left of x = xe"""
    q = R / (R - p) if p else 1.0
    on = lambda x, y: (cx + (x - cx) * q, cy + (y - cy) * q)
    yr = cy + math.sqrt(max(0.0, (R - p) ** 2 - (xe - p - cx) ** 2))
    yl = cy + math.sqrt(max(0.0, (R - p) ** 2 - (a + p - cx) ** 2))
    return (f"M{f(a)} {f(y0 + p)}" + _arc(p, (a + p, y0), 1) + f"H{f(xe - p)}" + _arc(p, (xe, y0 + p), 1) + f"V{f(yr)}"
            + _arc(p, on(xe - p, yr), 1) + _arc(R, on(a + p, yl), 1) + _arc(p, (a, yl), 1) + "Z")


def voice_tail(cx, cy, R, seam, tip, a_up, a_low, fillet=28, p=12, tip_r=14):
    """the voice half with a tail, as one outline of true arcs: round the disc from the seam's top, out along the
    tail's upper edge to the tip, back along its lower edge and on round the disc to the seam's bottom. The tail's
    edges aim at the disc's points a_up and a_low; each join is eased by a fillet that touches both the disc and the
    edge, so the tail grows out of the disc instead of being laid on it."""
    a = cx - seam / 2
    dx = a - p - cx
    dy = math.sqrt(max(0.0, (R - p) ** 2 - dx * dx))
    q = R / (R - p)
    ct, cb = (cx + dx * q, cy - dy * q), (cx + dx * q, cy + dy * q)
    on = lambda d: (cx + R * math.cos(math.radians(d)), cy + R * math.sin(math.radians(d)))

    def join(aim, other):
        """the fillet between the disc and the edge tip -> aim: (point on the disc, point on the edge)"""
        ux, uy = aim[0] - tip[0], aim[1] - tip[1]; L = math.hypot(ux, uy); ux, uy = ux / L, uy / L
        nx, ny = -uy, ux
        if nx * (other[0] - tip[0]) + ny * (other[1] - tip[1]) > 0:
            nx, ny = -nx, -ny
        ox, oy = tip[0] + nx * fillet - cx, tip[1] + ny * fillet - cy          # the edge moved out by the fillet
        b = ox * ux + oy * uy
        t = -b - math.sqrt(b * b - (ox * ox + oy * oy - (R + fillet) ** 2))
        fx, fy = ox + ux * t, oy + uy * t                                      # fillet centre, relative to the disc's
        k = R / (R + fillet)
        return (cx + fx * k, cy + fy * k), (cx + fx - nx * fillet, cy + fy - ny * fillet), (ux, uy)

    t1, l1, u1 = join(on(a_up), on(a_low))
    t2, l2, u2 = join(on(a_low), on(a_up))
    ang = math.acos(max(-1, min(1, u1[0] * u2[0] + u1[1] * u2[1])))
    d = tip_r / math.tan(ang / 2)
    k1, k2 = (tip[0] + u1[0] * d, tip[1] + u1[1] * d), (tip[0] + u2[0] * d, tip[1] + u2[1] * d)
    A = lambda r, pt, sw: f"A{f(r)} {f(r)} 0 0 {sw} {f(pt[0])} {f(pt[1])}"
    return (f"M{f(a)} {f(cy + dy)}V{f(cy - dy)}" + A(p, ct, 0) + A(R, t1, 0) + A(fillet, l1, 1) + f"L{f(k1[0])} {f(k1[1])}"
            + A(tip_r, k2, 0) + f"L{f(l2[0])} {f(l2[1])}" + A(fillet, t2, 1) + A(R, cb, 0) + A(p, (a, cy + dy), 0) + "Z")


def boost(tile_px):
    """optical size: below about 72 px the mark grows inside its tile, as small type is drawn wider"""
    return 1 + 0.18 * max(0.0, min(1.0, (72 - tile_px) / 46))


def disc_layers(spec, X=512.0, Y=None, k=1.0, snap=False, D=None):
    """the layers of a disc mark, its centre at (X, Y), k output units to one canvas unit. snap = every straight
    edge on a whole pixel: gaps a whole number of pixels and at least one, the pixels left over given to the top and
    bottom lines, which lose the most to the curve (an odd one to the middle). D = the diameter in pixels, if fixed."""
    Y = spec["cy"] * k if Y is None else Y
    R, s, g, p, n = spec["R"] * k, spec["seam"] * k, spec["gap"] * k, spec["p"] * k, 3
    if snap:
        s, g = max(1, round(s)), max(1, round(g))
        if D is None:
            D = round(2 * R)
            if (D - s) % 2:                                  # the seam stays in the middle of the disc
                D += 1 if 2 * R >= D else -1
        elif (D - s) % 2:
            s = s - 1 if s > 1 else s + 1
        if D >= 14:                                          # from 14 pixels up the lines stand 2 pixels apart
            g = max(g, 2)
        while D - (n - 1) * g < n * g and g > 1:             # never a gap wider than a line
            g -= 1
        kk = (D / 2) / spec["R"]
        R = D / 2
        top = round(Y - R); cy = top + R
        a0 = round(X - s / 2); cx = a0 + s / 2
        h, extra = divmod(D - (n - 1) * g, n)
        hs = [h] * n
        if extra == 1: hs[n // 2] += 1
        elif extra == 2: hs[0] += 1; hs[-1] += 1
        if p < 1: p = 0
    else:
        kk, cx, cy, top = k, X, Y, Y - R
        hs = [(2 * R - (n - 1) * g) / n] * n
    bands, y = [], top
    for h in hs:
        bands.append((y, y + h)); y += h + g
    a0, a1 = cx - s / 2, cx + s / 2
    t = spec.get("tail")
    if t:
        tip = (cx + t["tip"][0] * kk, cy + t["tip"][1] * kk)
        voice = voice_tail(cx, cy, R, s, tip, t["up"], t["low"], t["fillet"] * kk, p, t["tip_r"] * kk)
    else:
        voice = voice_half(cx, cy, R, a0, p)
    out = [("voice", voice)]
    for i, (y0, y1) in enumerate(bands):
        if "short" in spec and i == n - 1:
            xe = cx + spec["short"] * kk
            out.append(("words", short_slice(cx, cy, R, a1, y0, round(xe) if snap else xe, p)))
        else:
            out.append(("words", line_slice(cx, cy, R, a1, y0, y1, p)))
    return out


# ------------------------------------------------------------------ two marks tried and dropped
RAMBLE = dict(W=608, s=96, n=4, gap=72)


def ramble_1024():
    """the name, drawn: a line that rambles, then the straight lines it becomes"""
    W, s, n, gap = RAMBLE["W"], RAMBLE["s"], RAMBLE["n"], RAMBLE["gap"]
    r = (W - s) / (2 * n)
    wh = 2 * r + s
    H = wh + 2 * (gap + s)
    x0, y0 = C - W / 2, C - H / 2
    out = [("voice", wave(x0, y0 + wh / 2, r, s, n))]
    y = y0 + wh + gap
    for L in (W, W * 0.6):
        out.append(("words", rrect(x0, y, x0 + L, y + s, 12))); y += s + gap
    return out


HALVES = dict(R=232, gap=44)


def halves_1024():
    """two half discs on one line: your voice above it, your words below and a step along"""
    R, gap = HALVES["R"], HALVES["gap"]
    return [("voice", half_disc(C - R / 2, C - gap / 2, R, True, 12)), ("words", half_disc(C + R / 2, C + gap / 2, R, False, 12))]


MARKS = {"ramble": ramble_1024, "halves": halves_1024}
MARKS.update({k: (lambda k=k: disc_layers(SPECS[k])) for k in SPECS})
MARK_NAMES = [("disc", "disc"), ("open", "open lines"), ("short", "short last line"), ("bubble", "bubble")]
DROPPED = [("ramble", "reads as a spelling error"), ("halves", "says nothing about words")]

# ------------------------------------------------------------------ the app icon and its looks
TINT_L, TINT_D = "#A65F1E", "#E89A52"      # an example tint a person might choose
LOOKS = {
    "default":      dict(tile=PAGE, map={"voice": RED, "words": INK}),
    "dark":         dict(tile=INK, map={"voice": DRED, "words": PAGE}),
    "clear light":  dict(tile="rgba(255,255,255,.42)", edge="rgba(255,255,255,.7)", map={"voice": "rgba(22,22,22,.8)", "words": "rgba(22,22,22,.3)"}),
    "clear dark":   dict(tile="rgba(10,10,12,.42)", edge="rgba(255,255,255,.28)", map={"voice": "rgba(255,255,255,.95)", "words": "rgba(255,255,255,.34)"}),
    "tinted light": dict(tile="rgba(255,236,214,.62)", edge="rgba(255,255,255,.7)", map={"voice": TINT_L, "words": "rgba(166,95,30,.36)"}),
    "tinted dark":  dict(tile="rgba(16,14,12,.7)", edge="rgba(255,255,255,.22)", map={"voice": TINT_D, "words": "rgba(232,154,82,.38)"}),
}


def merged(layers):
    out = {}
    for r, d in layers:
        out[r] = out.get(r, "") + d
    return list(out.items())


def by_role(mark):
    return merged(MARKS[mark]())


def icon(mark, px, look="default", cls="", edge=None):
    """the app icon as inline svg. Above 200 px the exact vectors; at 200 px and under a disc mark is drawn again on
    whole pixels, a little larger in its tile, as the shipped icon is."""
    L = LOOKS[look]
    snap = mark in SPECS and px <= 200
    N = px if snap else 1024
    k = N / 1024
    body = f'<path d="{squircle(0, 0, N, N, 0.2237 * N)}" fill="{L["tile"]}"/>'
    if "edge" in L:
        body += f'<path d="{squircle(6 * k, 6 * k, 1012 * k, 1012 * k, 0.2237 * 1012 * k)}" fill="none" stroke="{L["edge"]}" stroke-width="{f(12 * k)}"/>'
    elif edge:
        body += f'<path d="{squircle(4 * k, 4 * k, 1016 * k, 1016 * k, 0.2237 * 1016 * k)}" fill="none" stroke="{edge}" stroke-width="{f(8 * k)}"/>'
    layers = merged(disc_layers(SPECS[mark], N / 2, SPECS[mark]["cy"] * k, k * boost(px), True)) if snap else by_role(mark)
    body += "".join(f'<path d="{d}" fill="{L["map"][r]}"/>' for r, d in layers)
    c = f' class="{cls}"' if cls else ""
    return f'<svg{c} viewBox="0 0 {N} {N}" width="{px}" height="{px}" aria-hidden="true">{body}</svg>'


def bare(mark, px, colour=None, pal=None):
    """the mark alone, as it sits beside the name or inside a window: in colour, or in one colour. At 32 px and
    under a disc mark is the pixel drawing, not the large one made small."""
    pal = pal or {"voice": RED, "words": INK}
    if mark in SPECS and px <= 32:
        if "tail" in SPECS[mark]:
            D = round(px * 14 / 16); D -= D % 2
            layers = disc_layers(SPECS[mark], px / 2, D / 2, D / (2 * SPECS[mark]["R"]), True, D)
        else:
            layers = disc_layers(SPECS[mark], px / 2, px / 2, px / 608, True, px)
        body = "".join(f'<path d="{d}" fill="{colour or pal[r]}"/>' for r, d in merged(layers))
        return f'<svg viewBox="0 0 {px} {px}" width="{px}" height="{px}" aria-hidden="true">{body}</svg>'
    box = {"disc": (208, 208, 608, 608), "open": (208, 208, 608, 608), "short": (208, 208, 608, 608),
           "bubble": (188, 180, 680, 680), "ramble": (208, 208, 608, 608), "halves": (152, 152, 720, 720)}[mark]
    body = "".join(f'<path d="{d}" fill="{colour or pal[r]}"/>' for r, d in by_role(mark))
    return f'<svg viewBox="{box[0]} {box[1]} {box[2]} {box[3]}" width="{px}" height="{px}" aria-hidden="true">{body}</svg>'


# ------------------------------------------------------------------ menu bar and tray: one picture per state
# Drawn on their own grids. mac: an 18 by 16 point box (the 2x file draws the same numbers twice as fine).
# tray: a 16 pixel box, for Windows and GNOME. Every straight edge sits on a whole unit.
def ready_glyph(mark, kind):
    """[path] for the mark at rest in one colour"""
    dx = 1 if kind == "mac" else 0
    if mark in SPECS:
        box = 18 if kind == "mac" else 16
        if "tail" in SPECS[mark]:                      # a 14 pixel disc, its tail reaching the foot of the box
            return [d for r, d in merged(disc_layers(SPECS[mark], box / 2, 7, 7 / SPECS[mark]["R"], True, 14))]
        return [d for r, d in merged(disc_layers(SPECS[mark], box / 2, 8, 16 / 608, True, 16))]
    if mark == "ramble":
        W = 18 if kind == "mac" else 16
        n = 4; r = (W - 2) / (2 * n)
        return [wave(0, 1 + r, r, 2, n), rrect(0, 2 * r + 5, W, 2 * r + 7), rrect(0, 2 * r + 10, round(W * 0.6), 2 * r + 12)]
    if mark == "halves":
        return [half_disc(6 + dx, 7, 6, True), half_disc(10 + dx, 8, 6, False)]
    raise KeyError(mark)


STATE_GEO = {
    "mac": dict(box=(18, 16), sky=dict(x=0, w=2, gap=2, hs=(8, 16, 11, 13, 5), ground=16), dots=dict(x=0, d=4, gap=3, y=6),
                need=dict(apex=(9, 0.5), half=9, ground=16, edge=1, bar=(8, 5, 10, 10), dot=(8, 11, 10, 13))),
    "tray": dict(box=(16, 16), sky=dict(x=1, w=2, gap=1, hs=(7, 15, 10, 12, 5), ground=15), dots=dict(x=0, d=4, gap=2, y=6),
                 need=dict(apex=(8, 1), half=8, ground=15, edge=1, bar=(7, 5, 9, 10), dot=(7, 11, 9, 13))),
}
STATES = ("ready", "listening", "writing", "needs")


def _inset_tri(pts, d):
    n, lines = 3, []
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


def glyph(mark, state, kind, fg, coloured=True, dark=False, px=None):
    """inline svg at one unit per css pixel (so a 2x screen draws it twice as fine)"""
    g = STATE_GEO[kind]; W, H = g["box"]
    red, blue, yel = (DRED, DBLUE, DYEL) if dark else (RED, BLUE, YEL)
    if state == "ready":
        body = "".join(f'<path d="{d}" fill="{fg}"/>' for d in ready_glyph(mark, kind))
    elif state == "listening":
        s = g["sky"]
        body = "".join(f'<path d="{rrect(s["x"] + i * (s["w"] + s["gap"]), s["ground"] - h, s["x"] + i * (s["w"] + s["gap"]) + s["w"], s["ground"])}" fill="{red if coloured else fg}"/>'
                       for i, h in enumerate(s["hs"]))
    elif state == "writing":
        s = g["dots"]
        body = "".join(f'<path d="{circle(s["x"] + i * (s["d"] + s["gap"]) + s["d"] / 2, s["y"] + s["d"] / 2, s["d"] / 2)}" fill="{blue if coloured else fg}"/>' for i in range(3))
    else:
        n = g["need"]; (ax, ay), hw, gr = n["apex"], n["half"], n["ground"]
        tri = [(ax, ay), (ax + hw, gr), (ax - hw, gr)]
        mk = f'<path d="{rrect(*n["bar"])}{rrect(*n["dot"])}"'
        if coloured:
            body = (f'<path d="{rpoly(tri, 1)}" fill="{yel if dark else INK}"/><path d="{rpoly(_inset_tri(tri, n["edge"]), 0.5)}" fill="{yel}"/>' + mk + f' fill="{INK}"/>')
        else:
            body = f'<path d="{rpoly(tri, 1)}{rrect(*n["bar"])}{rrect(*n["dot"])}" fill="{fg}" fill-rule="evenodd"/>'
    k = (px / H) if px else 1
    return f'<svg viewBox="0 0 {W} {H}" width="{f(W * k)}" height="{f(H * k)}" aria-hidden="true">{body}</svg>'
