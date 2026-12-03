#!/usr/bin/env python3
"""Marks v3, round two: the three finalists, refined, on one sheet.

Each finalist is drawn on the 1024 canvas with a module of 32 and drawn again on its own pixel grid at every size up
to 200 px (snap). The menu bar and tray pictures are drawn on their own point grids, one colour, beside the family's
listening, writing and needs signs.

    python3 marks-v3/finalists.py    # writes marks-v3/finalists.html; shot.sh makes finalists.png
"""
import io, math, pathlib, sys
from PIL import Image, ImageDraw

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / "v2" / "marks"))
import make as M  # noqa: E402
from explore import rsvg, uri, half_ring, BAR_L, BAR_D  # noqa: E402

f, rrect, circle, squircle, T, boost = M.f, M.rrect, M.circle, M.squircle, M.T, M.boost
PAGE, INK, RED, DRED = M.PAGE, M.INK, M.RED, M.DRED


# ---------------------------------------------------------------- the disc, cut: exact arcs
def seg_left(cx, cy, R, a):
    """the part of a disc left of the line x = a (a at or left of the centre)"""
    s = math.sqrt(max(0.0, R * R - (a - cx) ** 2))
    return f"M{f(a)} {f(cy - s)}A{f(R)} {f(R)} 0 0 0 {f(a)} {f(cy + s)}Z"


def slice_right(cx, cy, R, a, y0, y1):
    """the part of a disc right of x = a and between y0 and y1: flat on the left, top and bottom, the circle on the right"""
    s = math.sqrt(max(0.0, R * R - (a - cx) ** 2))
    xr = lambda y: cx + math.sqrt(max(0.0, R * R - (y - cy) ** 2))
    ys, ye = max(y0, cy - s), min(y1, cy + s)
    d = f"M{f(a)} {f(ys)}"
    top = (xr(y0), y0) if y0 > cy - s else (a, ys)
    if y0 > cy - s: d += f"H{f(top[0])}"
    end = (xr(y1), y1) if y1 < cy + s else (a, ye)
    d += f"A{f(R)} {f(R)} 0 0 1 {f(end[0])} {f(end[1])}"
    if y1 < cy + s: d += f"H{f(a)}"
    return d + "Z"


def slice_pts(cx, cy, R, x0, x1, y0, y1, steps=64):
    """the same cut pieces as points, for the pixel renderer: the disc inside the box x0..x1, y0..y1"""
    pts = []
    for k in range(steps * 4):
        a = 2 * math.pi * k / (steps * 4)
        pts.append((cx + R * math.cos(a), cy + R * math.sin(a)))
    # clip the circle polygon to the box (Sutherland-Hodgman)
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
    def xcut(v):
        return lambda p, q: (v, p[1] + (q[1] - p[1]) * (v - p[0]) / (q[0] - p[0]))
    def ycut(v):
        return lambda p, q: (p[0] + (q[0] - p[0]) * (v - p[1]) / (q[1] - p[1]), v)
    for inside, cut in ((lambda p: p[0] >= x0, xcut(x0)), (lambda p: p[0] <= x1, xcut(x1)),
                        (lambda p: p[1] >= y0, ycut(y0)), (lambda p: p[1] <= y1, ycut(y1))):
        pts = clip(pts, inside, cut)
        if not pts: break
    return pts


# ---------------------------------------------------------------- finalist 1: the disc that becomes lines
# On the 1024 canvas: a disc 19 modules across (608), cut down the middle by a gap of 1.25 modules (40). The left
# half is your voice. The right half is cut into three lines by two more gaps of the same 40, so the lines are
# 176 tall. At small sizes every gap stays at least one whole pixel and the leftover pixels go to the top and bottom
# lines, which lose the most to the curve.
DISC = dict(R=304, gap=40, lines=3)


def disc_geom(t):
    b = boost(t.S) if t.snap else 1.0
    k = t.k * b
    R, g = DISC["R"] * k, DISC["gap"] * k
    cx, cy = t.X(512), t.Y(512)
    n = DISC["lines"]
    if t.snap:
        g = max(1, round(g))
        D = round(2 * R); R = D / 2
        top = round(cy - R); cy = top + R
        a0 = round(cx - g / 2); cx = a0 + g / 2
        h = (D - (n - 1) * g) // n
        extra = (D - (n - 1) * g) - n * h
        hs = [h] * n
        for i in range(extra): hs[0 if i % 2 == 0 else -1] += 1
    else:
        top = cy - R
        hs = [(2 * R - (n - 1) * g) / n] * n
    bands, y = [], top
    for h in hs:
        bands.append((y, y + h)); y += h + g
    return dict(cx=cx, cy=cy, R=R, a0=cx - g / 2, a1=cx + g / 2, bands=bands)


def art_disc(t, look="full"):
    """the winner, as it ships: v2/marks/make.py's own drawing, corners rounded, snapped per size"""
    return [(role, d) for role, d, _ in M.art_mark(t, "full")]


# ---------------------------------------------------------------- finalist 2: the wave
# Two half rings 13.5 modules across (432) and 4 thick (128): the red one stands on the line, the ink one hangs
# under it, 0.75 module (24) lower. 23 by 14.25 modules.
WAVE = dict(R=216, r=88, gap=24)


def art_wave(t, look="full"):
    b = boost(t.S) if t.snap else 1.0
    k = t.k * b
    R, r, g = WAVE["R"] * k, WAVE["r"] * k, WAVE["gap"] * k
    cx, cy = t.X(512), t.Y(512)
    if t.snap:
        th = max(2, round(R - r)); r = max(1, round(r)); R = r + th; g = max(1, round(g))
    c1 = cx - (R + r) / 2
    m = cy - g / 2
    if t.snap:
        c1 = round(c1); m = round(m)
    c2 = c1 + R + r
    return [("red", half_ring(c1, m, R, r, "up")), ("ink", half_ring(c2, m + g, R, r, "down"))]


# ---------------------------------------------------------------- finalist 3: the microphone
MIC = dict(w=192, top=184, bottom=552, cR=208, cr=144, stem=64, foot=(384, 640), base=64, low=808)


def art_mic(t, look="full"):
    b = boost(t.S) if t.snap else 1.0
    k = t.k * b
    X = lambda u: t.X(512 + (u - 512) * b)
    Y = lambda u: t.Y(512 + (u - 512) * b)
    s = (lambda v: round(v)) if t.snap else (lambda v: v)
    w = MIC["w"] * k
    if t.snap: w = max(2, round(w / 2) * 2)
    cx = s(X(512) - w / 2) + w / 2
    top, bot = s(Y(MIC["top"])), s(Y(MIC["bottom"]))
    cap = rrect(cx - w / 2, top, cx + w / 2, bot, w / 2)
    ccy = bot - w / 2
    th = max(1, s((MIC["cR"] - MIC["cr"]) * k)); cr = MIC["cr"] * k
    if t.snap: cr = round(cr)
    cR = cr + th
    cradle = half_ring(cx, ccy, cR, cr, "down")
    sw = max(1, s(MIC["stem"] * k))
    base_top = s(Y(MIC["low"] - MIC["base"]))
    stem = rrect(cx - sw / 2, ccy + cR - 1, cx + sw / 2, base_top)
    bw = s((MIC["foot"][1] - MIC["foot"][0]) * k)
    base = rrect(cx - bw / 2, base_top, cx + bw / 2, base_top + max(1, s(MIC["base"] * k)), max(0, MIC["base"] * k * 0.3))
    return [("red", cap), ("ink", cradle + stem + base)]


FINALISTS = [
    ("half and lines", art_disc,
     "One disc, said and written: the left half your voice, the right half the three lines it becomes. Calm as a circle, it reads in one colour and at 16 points.",
     "Squint and it is the half-filled circle that means contrast, and beside letters its lines can read as an E: the gaps must stay open and the name keeps a wide gap."),
    ("wave", art_wave,
     "A sound wave built from two Bauspiel arches, red above the line and ink below it: one gesture, and it says ramble.",
     "Wide and low, it leaves the tile half empty, and a plain tilde is anybody's; it says sound more than words."),
    ("microphone", art_mic,
     "The sign everyone knows for voice, built from the kit: a red capsule in an ink cradle. Nobody has to learn it.",
     "It is the SF Symbol microphone, which Apple forbids in app icons, and every dictation app already has one."),
]

LOOKS = {
    "default": (PAGE, {"ink": INK, "red": RED}),
    "dark": (INK, {"ink": PAGE, "red": DRED}),
    "tinted": ("#000000", {"ink": "#575757", "red": "#FFFFFF"}),
}


def icon(fn, px, look="default"):
    snap = px <= 200
    N = px if snap else 1024
    tile, cols = LOOKS[look]
    t = T(0, 0, N, snap)
    body = "".join(f'<path d="{d}" fill="{cols[role]}"/>' for role, d in fn(t))
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {N} {N}" width="{px}" height="{px}">'
            f'<path d="{squircle(0, 0, N, N, 0.2237 * N)}" fill="{tile}"/>{body}</svg>')


# ---------------------------------------------------------------- menu bar: each finalist's own point grid (18 by 16)
def glyph_disc(d):
    """disc 16 across, centred; the cut 2 points wide down the middle; three lines 4 points tall, 2 apart (as it ships)"""
    return [(shape, geo) for shape, geo, _ in M.glyph_ops("mac", "ready", False)]


def ring_pts(cx, cy, R, r, up, steps=48):
    a = [math.pi + math.pi * k / steps for k in range(steps + 1)] if up else [math.pi * k / steps for k in range(steps + 1)]
    outer = [(cx + R * math.cos(t), cy + R * math.sin(t)) for t in a]
    inner = [(cx + r * math.cos(t), cy + r * math.sin(t)) for t in reversed(a)]
    return outer + inner


def glyph_wave(d):
    """two half rings 10 across and 2 thick, the second 2 points lower: 18 by 12"""
    return [("poly", ring_pts(5, 8, 5, 3, True)), ("poly", ring_pts(13, 8 + 2 - 0, 5, 3, False))]


def glyph_mic(d):
    cap = M.rpoly_pts([(7, 0), (11, 0), (11, 9), (7, 9)], 2)
    return [("poly", cap), ("poly", ring_pts(9, 7, 6, 4, False)), ("rect", (8, 12.5, 10, 14)), ("rect", (5, 14, 13, 16))]


GLYPHS = {"half and lines": glyph_disc, "wave": glyph_wave, "microphone": glyph_mic}


def raster(ops, fg, scale=1, box=(18, 16), ss=16):
    S = scale * ss
    im = Image.new("RGBA", (box[0] * S, box[1] * S), (0, 0, 0, 0))
    dr = ImageDraw.Draw(im)
    for shape, geo in ops:
        if shape == "poly":
            dr.polygon([(x * S, y * S) for x, y in geo], fill=fg)
        else:
            a, b, c, e = geo; dr.rectangle([a * S, b * S, c * S - 1, e * S - 1], fill=fg)
    return im.resize((box[0] * scale, box[1] * scale), Image.BOX)


def img(a, b=None, w=None, h=None, cls=""):
    srcset = f' srcset="{uri(a)} 1x, {uri(b)} 2x"' if b else ""
    return f'<img class="{cls}" src="{uri(a)}"{srcset} width="{w or a.width}" height="{h or a.height}" alt="">'


CSS = """
:root { --ink:#161616; --page:#FBFAF6; --grey:#6B6962; }
* { box-sizing: border-box; }
body { margin: 0; background: var(--page); color: var(--ink); font: 400 15px/21px -apple-system, "SF Pro Text", system-ui, sans-serif; }
.wrap { padding: 48px 48px 56px; width: 1560px; }
h1 { font: 800 44px/48px -apple-system, system-ui; letter-spacing: -.02em; margin: 0 0 8px; }
.sub { color: var(--grey); margin: 0 0 36px; }
.cols { display: grid; grid-template-columns: repeat(3, 1fr); gap: 28px; }
.col { display: grid; gap: 14px; align-content: start; }
.n { display: flex; align-items: baseline; gap: 10px; } .n i { font: 700 13px/16px system-ui; color: #B02A1A; font-style: normal; }
.n b { font: 800 26px/30px system-ui; letter-spacing: -.01em; }
.hero { display: grid; place-items: center; height: 440px; border-radius: 18px; background: linear-gradient(170deg, #EFEBE2, #DCD6C9); }
.two { display: grid; grid-template-columns: 1fr 1fr; gap: 14px; }
.tile { display: grid; place-items: center; height: 200px; border-radius: 16px; }
.wl { background: linear-gradient(170deg, #EFEBE2, #DCD6C9); }
.wd { background: linear-gradient(170deg, #34332F, #121211); }
.lad { display: flex; align-items: flex-end; justify-content: space-around; padding: 18px 10px 14px; border-radius: 16px; }
.lad figure { margin: 0; display: grid; justify-items: center; gap: 6px; }
.cap { font: 600 11px/14px system-ui; color: var(--grey); }
.wd .cap { color: #9A978F; }
.bar { height: 24px; border-radius: 6px; display: flex; align-items: center; gap: 16px; padding: 0 12px; }
.bar img, .zz img { image-rendering: pixelated; display: block; }
.zz { display: flex; gap: 10px; align-items: center; }
.zz img { border-radius: 4px; }
.why { margin: 0; } .weak { margin: 0; color: var(--grey); }
.why b, .weak b { font-weight: 700; color: var(--ink); }
"""


def sheet():
    cols = []
    for i, (name, fn, why, weak) in enumerate(FINALISTS):
        P = lambda px, look="default": rsvg(icon(fn, px, look), px, px)
        go = GLYPHS[name](None)
        mL1, mL2, mD1, mD2 = raster(go, INK), raster(go, INK, 2), raster(go, PAGE), raster(go, PAGE, 2)
        st = ("listening", "writing", "needs")
        barL = f'<div class="bar" style="background:{BAR_L}">{img(mL1, mL2)}' + "".join(img(M.glyph("mac", s, "mac light", False, 1), M.glyph("mac", s, "mac light", False, 2)) for s in st) + '</div>'
        barD = f'<div class="bar" style="background:{BAR_D}">{img(mD1, mD2)}' + "".join(img(M.glyph("mac", s, "mac dark", False, 1), M.glyph("mac", s, "mac dark", False, 2)) for s in st) + '</div>'
        z = lambda im, bg: M.zoom(im, bg, 6)
        zz = (f'<div class="zz">{img(z(mL1, BAR_L))}{img(z(M.glyph("mac", "listening", "mac light", False, 1), BAR_L))}'
              f'{img(z(mD1, BAR_D))}<span class="cap">ready, listening, ready on dark: 1x, 6 times</span></div>')
        def lad(look, wall):
            return (f'<div class="lad {wall}">' + "".join(f'<figure>{img(P(px, look), w=px, h=px)}<span class="cap">{px}</span></figure>' for px in (60, 29))
                    + "".join(f'<figure>{img(P(px, l), w=px, h=px)}<span class="cap">{l} {px}</span></figure>' for px, l in ((60, "dark" if look == "default" else "default"),)) + '</div>')
        cols.append(f'''<div class="col">
<div class="n"><i>{i + 1}</i><b>{name}</b>{"<i>chosen</i>" if i == 0 else ""}</div>
<div class="hero">{img(P(360) if False else rsvg(icon(fn, 360), 360, 360), w=360, h=360)}</div>
<div class="two"><div class="tile wd">{img(rsvg(icon(fn, 180, "dark"), 180, 180), w=180, h=180)}</div><div class="tile wd">{img(P(180, "tinted"), w=180, h=180)}</div></div>
<div class="two"><div class="lad wl"><figure>{img(P(60), w=60, h=60)}<span class="cap">60</span></figure><figure>{img(P(29), w=29, h=29)}<span class="cap">29</span></figure></div>
<div class="lad wd"><figure>{img(P(60, "dark"), w=60, h=60)}<span class="cap">60</span></figure><figure>{img(P(29, "dark"), w=29, h=29)}<span class="cap">29</span></figure><figure>{img(P(29, "tinted"), w=29, h=29)}<span class="cap">tinted</span></figure></div></div>
{barL}{barD}{zz}
<p class="why"><b>Right:</b> {why}</p>
<p class="weak"><b>Weak:</b> {weak}</p>
</div>''')
    html = (f'<!doctype html><meta charset="utf-8"><style>{CSS}</style><div class="wrap"><h1>marks v3: three finalists, and the winner</h1>'
            f'<p class="sub">iPhone icon at 360; dark and tinted at 180; 60 and 29 drawn on their own pixels; the Mac menu bar picture at 16 points in one colour, ready beside listening, writing and needs.</p>'
            f'<div class="cols">{"".join(cols)}</div></div>')
    (HERE / "finalists.html").write_text(html)


if __name__ == "__main__":
    sheet()
    print("wrote", HERE / "finalists.html")
