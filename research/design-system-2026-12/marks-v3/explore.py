#!/usr/bin/env python3
"""Marks v3, round one: sixteen candidates drawn from the Bauspiel kit, on one comparison sheet.

Every candidate is drawn on the 1024 app icon canvas as (role, path) pairs, role "ink" or "red". The small sizes are
the same vectors, grown a little (the optical boost) and left to the rasteriser: this round compares ideas, the
finalists get their own pixel drawings. The 16 px menu bar picture is the one colour drawing fitted to the Mac's
18 by 16 point box and box-filtered from 16 times finer, beside the family's own listening, writing and needs signs.

    python3 marks-v3/explore.py      # writes marks-v3/sheet.html and, with shot.sh, marks-v3/sheet.png
"""
import base64, io, math, pathlib, subprocess, sys
from PIL import Image, ImageDraw

HERE = pathlib.Path(__file__).resolve().parent
V2 = HERE.parent / "v2"
sys.path.insert(0, str(V2 / "marks"))
import make as M  # noqa: E402  (the system's shapes, colours and menu bar signs)

f, rrect, circle, squircle = M.f, M.rrect, M.circle, M.squircle
PAGE, INK, RED, DRED = M.PAGE, M.INK, M.RED, M.DRED


# ---------------------------------------------------------------- kit pieces as path data
def half_disc(cx, cy, R, face):
    """A half-disc whose round side faces up, down, left or right; (cx, cy) is the middle of its flat side."""
    return {"up": f"M{f(cx - R)} {f(cy)}A{f(R)} {f(R)} 0 0 1 {f(cx + R)} {f(cy)}Z",
            "down": f"M{f(cx - R)} {f(cy)}A{f(R)} {f(R)} 0 0 0 {f(cx + R)} {f(cy)}Z",
            "right": f"M{f(cx)} {f(cy - R)}A{f(R)} {f(R)} 0 0 1 {f(cx)} {f(cy + R)}Z",
            "left": f"M{f(cx)} {f(cy - R)}A{f(R)} {f(R)} 0 0 0 {f(cx)} {f(cy + R)}Z"}[face]


def half_ring(cx, cy, R, r, face):
    if face == "up":
        return f"M{f(cx - R)} {f(cy)}A{f(R)} {f(R)} 0 0 1 {f(cx + R)} {f(cy)}H{f(cx + r)}A{f(r)} {f(r)} 0 0 0 {f(cx - r)} {f(cy)}Z"
    if face == "down":
        return f"M{f(cx - R)} {f(cy)}A{f(R)} {f(R)} 0 0 0 {f(cx + R)} {f(cy)}H{f(cx + r)}A{f(r)} {f(r)} 0 0 1 {f(cx - r)} {f(cy)}Z"
    if face == "right":
        return f"M{f(cx)} {f(cy - R)}A{f(R)} {f(R)} 0 0 1 {f(cx)} {f(cy + R)}V{f(cy + r)}A{f(r)} {f(r)} 0 0 0 {f(cx)} {f(cy - r)}Z"
    return f"M{f(cx)} {f(cy - R)}A{f(R)} {f(R)} 0 0 0 {f(cx)} {f(cy + R)}V{f(cy + r)}A{f(r)} {f(r)} 0 0 1 {f(cx)} {f(cy - r)}Z"


def ring(cx, cy, R, r):
    return circle(cx, cy, R) + circle(cx, cy, r)


def arch_block(x0, y0, x1, y1, r, cut="bottom", rc=0):
    """A block with a half-disc of radius r cut from the middle of its bottom (an arch) or top (a cradle)."""
    cx = (x0 + x1) / 2
    if cut == "bottom":
        return (f"M{f(x0)} {f(y1)}V{f(y0 + rc)}A{f(rc)} {f(rc)} 0 0 1 {f(x0 + rc)} {f(y0)}H{f(x1 - rc)}"
                f"A{f(rc)} {f(rc)} 0 0 1 {f(x1)} {f(y0 + rc)}V{f(y1)}H{f(cx + r)}A{f(r)} {f(r)} 0 0 0 {f(cx - r)} {f(y1)}Z")
    return (f"M{f(x0)} {f(y0)}V{f(y1 - rc)}A{f(rc)} {f(rc)} 0 0 0 {f(x0 + rc)} {f(y1)}H{f(x1 - rc)}"
            f"A{f(rc)} {f(rc)} 0 0 0 {f(x1)} {f(y1 - rc)}V{f(y0)}H{f(cx + r)}A{f(r)} {f(r)} 0 0 1 {f(cx - r)} {f(y0)}Z")


# ---------------------------------------------------------------- the candidates
# each returns [(role, d, fill_rule)], on the 1024 canvas, centred on 512 by eye
def c_wave():
    """two half rings: the red one arches over the line, the ink one hangs under it"""
    R, r, g = 184, 88, 20
    m = 512
    c1, c2 = 512 - (R + r) / 2, 512 + (R + r) / 2
    return [("red", half_ring(c1, m - g / 2, R, r, "up"), None), ("ink", half_ring(c2, m + g / 2, R, r, "down"), None)]


def c_arches():
    """the same wave from two Bauspiel arch blocks, one turned over"""
    R, r, g, rc = 176, 80, 20, 28
    t = R - r
    m = 512
    x0 = 512 - (4 * R - t) / 2
    return [("red", arch_block(x0, m - g / 2 - R, x0 + 2 * R, m - g / 2, r, "bottom", rc), None),
            ("ink", arch_block(x0 + 2 * R - t, m + g / 2, x0 + 4 * R - t, m + g / 2 + R, r, "top", rc), None)]


def c_mic():
    """the microphone from the kit: a red capsule in an ink cradle on a stand"""
    dy = 40
    cap = rrect(416, 160 + dy, 608, 512 + dy, 96)
    cradle = half_ring(512, 416 + dy, 208, 144, "down")
    stem = rrect(480, 620 + dy, 544, 720 + dy)
    base = rrect(384, 720 + dy, 640, 784 + dy, 20)
    return [("red", cap, None), ("ink", cradle + stem + base, None)]


def c_bubble():
    """a speech block: the words an ink block, the voice its red tail"""
    dy = -16
    return [("ink", rrect(224, 224 + dy, 800, 664 + dy, 112), None),
            ("red", f"M288 {f(856 + dy)}V{f(696 + dy)}A160 160 0 0 1 448 {f(856 + dy)}Z", None)]


def c_caret():
    """a line of words in ink, and your voice the red cursor standing at its end"""
    dx = 8
    return [("ink", rrect(208 + dx, 592, 640 + dx, 704, 20), None), ("red", rrect(688 + dx, 320, 800 + dx, 704, 20), None)]


def c_gate():
    """the Bauspiel arch, and the red half-disc that was cut from it rising in its door"""
    dy = 64
    return [("ink", arch_block(224, 256 + dy, 800, 640 + dy, 192, "bottom", 36), None),
            ("red", half_disc(512, 640 + dy, 156, "up"), None)]


def c_voicedisc():
    """an ink disc with your voice standing in it, centred on its line"""
    cols = "".join(rrect(512 - 40 + (i - 1) * 128, 512 - h / 2, 512 + 40 + (i - 1) * 128, 512 + h / 2, 40) for i, h in enumerate((208, 384, 272)))
    return [("ink", circle(512, 512, 300), None), ("red", cols, None)]


def c_split():
    """a disc split on the line: your voice above, the words below"""
    g = 28
    return [("red", half_disc(512, 512 - g / 2, 288, "up"), None), ("ink", half_disc(512, 512 + g / 2, 288, "down"), None)]


def c_sun():
    """a red half-disc rising over lines of words"""
    return [("red", half_disc(512, 488, 232, "up"), None),
            ("ink", rrect(224, 528, 800, 616, 20) + rrect(320, 664, 704, 752, 20), None)]


def c_call():
    """your voice and the sound it makes: a red disc and one ink arc"""
    return [("red", circle(432, 512, 144), None), ("ink", half_ring(432, 512, 304, 208, "right"), None)]


def c_ocaret():
    """the o of openramble just typed, your voice the cursor after it"""
    return [("ink", ring(432, 576, 176, 80), "evenodd"), ("red", rrect(656, 256, 752, 752, 20), None)]


def c_drop():
    """a red drop of speech landing on a line"""
    d = f"M320 640L320 432A208 208 0 0 1 528 224A208 208 0 0 1 736 432A208 208 0 0 1 528 640Z"
    return [("red", d, None), ("ink", rrect(224, 704, 800, 800, 20), None)]


def c_standlie():
    """your voice stands, the writing lies down"""
    dx = -16
    return [("red", rrect(256 + dx, 224, 384 + dx, 800, 20), None), ("ink", rrect(432 + dx, 672, 800 + dx, 800, 20), None)]


def c_toline():
    """your voice, and then the line it becomes"""
    cols = "".join(rrect(208 + i * 104, 512 - h / 2, 272 + i * 104, 512 + h / 2, 32) for i, h in enumerate((176, 352, 240)))
    return [("red", cols, None), ("ink", rrect(528, 480, 816, 544, 32), None)]


def c_letter():
    """R for ramble: a column, a red bowl, a triangle leg"""
    return [("ink", rrect(272, 224, 384, 800, 16), None), ("red", half_disc(416, 400, 176, "right"), None),
            ("ink", M.rpoly([(416, 608), (720, 800), (416, 800)], 16), None)]


def c_quote():
    """what you said, set apart: a red column beside lines of words"""
    return [("red", rrect(224, 272, 320, 752, 20), None),
            ("ink", rrect(384, 272, 800, 368, 20) + rrect(384, 464, 800, 560, 20) + rrect(384, 656, 640, 752, 20), None)]


def disc_slice(cx, cy, R, x0, y0, y1, steps=48):
    """the part of a disc right of x0 and between y0 and y1, as a path: flat on the left, the circle on the right"""
    lim = math.sqrt(max(0.0, R * R - (x0 - cx) ** 2))
    ys, ye = max(y0, cy - lim), min(y1, cy + lim)
    th = lambda y: math.atan2(y - cy, math.sqrt(max(0.0, R * R - (y - cy) ** 2)))
    pts = [(x0, ys)]
    if ys == y0: pts.append((cx + math.sqrt(R * R - (y0 - cy) ** 2), y0))
    a0, a1 = th(ys), th(ye)
    pts += [(cx + R * math.cos(a0 + (a1 - a0) * k / steps), cy + R * math.sin(a0 + (a1 - a0) * k / steps)) for k in range(steps + 1)]
    if ye == y1: pts.append((x0, y1))
    return "M" + "L".join(f"{f(x)} {f(y)}" for x, y in pts) + "Z"


def c_halflines():
    """a disc: its left half your voice, its right half the lines it becomes"""
    R, g, n, lg = 300, 28, 3, 44
    cx, cy = 512, 512
    h = (2 * R - (n - 1) * lg) / n
    bars = "".join(disc_slice(cx, cy, R, cx + g / 2, cy - R + i * (h + lg), cy - R + i * (h + lg) + h) for i in range(n))
    return [("red", half_disc(cx - g / 2, cy, R, "left"), None), ("ink", bars, None)]


def c_halves():
    """two half-discs on one line: your voice above it, the words below it, a wave in two blocks"""
    R, g = 168, 24
    c1, c2 = 512 - R - g / 2, 512 + R + g / 2
    return [("red", half_disc(c1, 512 - g / 2, R, "up"), None), ("ink", half_disc(c2, 512 + g / 2, R, "down"), None)]


def c_boldwave():
    """the wave, bolder: rings 1.9 times as wide as they are thick"""
    R, r, g = 216, 88, 24
    c1, c2 = 512 - (R + r) / 2, 512 + (R + r) / 2
    return [("red", half_ring(c1, 512 - g / 2, R, r, "up"), None), ("ink", half_ring(c2, 512 + g / 2, R, r, "down"), None)]


def c_wavetoline():
    """your voice arches up, then lies down as a line"""
    R, r, g = 176, 72, 28
    t = R - r
    x0 = 512 - (2 * R + g + 288) / 2
    cx = x0 + R
    y = 512 + R / 2
    return [("red", half_ring(cx, y, R, r, "up"), None), ("ink", rrect(cx + R + g, y - t, cx + R + g + 288, y, 20), None)]


CANDS = [
    ("wave", "Two half rings: your voice arches over the line, the words hang under it.", c_wave),
    ("arches", "The same wave from two Bauspiel arches, one turned over.", c_arches),
    ("mic", "The microphone from the kit: a red capsule in an ink cradle.", c_mic),
    ("bubble", "A speech block: the words in ink, the voice its red tail.", c_bubble),
    ("caret", "A line of words, and your voice the red cursor at its end.", c_caret),
    ("gate", "The Bauspiel arch, and the red half cut from it in its door.", c_gate),
    ("voice disc", "An ink disc with your voice standing in it.", c_voicedisc),
    ("split", "A disc split on the line: voice above, words below.", c_split),
    ("sun", "A red half-disc rising over lines of words.", c_sun),
    ("call", "Your voice and the sound it makes: a disc and one arc.", c_call),
    ("o caret", "The o of openramble typed, your voice the cursor after it.", c_ocaret),
    ("drop", "A red drop of speech landing on a line.", c_drop),
    ("stand, lie", "Your voice stands, the writing lies down.", c_standlie),
    ("to line", "Your voice, then the line it becomes.", c_toline),
    ("letter R", "R for ramble: a column, a red bowl, a triangle leg.", c_letter),
    ("quote", "What you said, set apart: a red column beside lines.", c_quote),
    ("half and lines", "A disc: one half your voice, the other half the lines it becomes.", c_halflines),
    ("halves", "Two half-discs on one line: voice above, words below.", c_halves),
    ("bold wave", "The wave, heavier: rings nearly twice as wide as thick.", c_boldwave),
    ("wave to line", "Your voice arches up, then lies down as a line.", c_wavetoline),
]

# ---------------------------------------------------------------- drawing
LOOK = {
    "default": (PAGE, {"ink": INK, "red": RED}),
    "dark": (INK, {"ink": PAGE, "red": DRED}),
    "tinted": ("#1A1A1C", {"ink": "rgba(255,255,255,.36)", "red": "#FFFFFF"}),
}


def art_svg(parts, colours, scale=1.0):
    g = "".join(f'<path d="{d}" fill="{colours[role]}"{f" fill-rule=\"{rule}\"" if rule else ""}/>' for role, d, rule in parts)
    if scale != 1.0:
        g = f'<g transform="translate(512 512) scale({scale:.4f}) translate(-512 -512)">{g}</g>'
    return g


def icon_svg(parts, px, look="default"):
    tile, cols = LOOK[look]
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="{px}" height="{px}">'
            f'<path d="{squircle(0, 0, 1024, 1024, 0.2237 * 1024)}" fill="{tile}"/>{art_svg(parts, cols, M.boost(px))}</svg>')


def rsvg(svg, w, h):
    out = subprocess.run(["rsvg-convert", "-w", str(w), "-h", str(h)], input=svg.encode(), capture_output=True, check=True).stdout
    return Image.open(io.BytesIO(out)).convert("RGBA")


def bbox(parts):
    im = rsvg(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">{art_svg(parts, {"ink": "#000", "red": "#000"})}</svg>', 1024, 1024)
    return im.getchannel("A").getbbox()


def mono_svg(parts, fg):
    """one colour: red lying on ink is cut out of it (with a gap); red beside ink keeps the same colour"""
    ink = [p for p in parts if p[0] == "ink"]; red = [p for p in parts if p[0] == "red"]
    over = bool(ink) and any(inside(d, ink) for _, d, _ in red)
    if not over:
        return art_svg(parts, {"ink": fg, "red": fg})
    hole = "".join(f'<path d="{d}" fill="#000" stroke="#000" stroke-width="56"/>' for _, d, _ in red)
    body = "".join(f'<path d="{d}" fill="#fff"{f" fill-rule=\"{r}\"" if r else ""}/>' for _, d, r in ink)
    return (f'<mask id="m" maskUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024">{body}{hole}'
            + "".join(f'<path d="{d}" fill="#fff"/>' for _, d, _ in red) + f'</mask><rect width="1024" height="1024" fill="{fg}" mask="url(#m)"/>')


def inside(d, ink):
    a = rsvg(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><path d="{d}"/></svg>', 128, 128).getchannel("A")
    b = rsvg(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">' + "".join(f'<path d="{x}"/>' for _, x, _ in ink) + '</svg>', 128, 128).getchannel("A")
    from PIL import ImageChops
    return ImageChops.multiply(a, b).getbbox() is not None


def menubar(parts, fg, scale=1, box=(18, 16), ss=16):
    """the one colour drawing fitted to the Mac's 18 by 16 point box, box-filtered from ss times finer"""
    x0, y0, x1, y1 = bbox(parts)
    w, h = x1 - x0, y1 - y0
    k = min(box[0] / w, box[1] / h)
    vw, vh = box[0] / k, box[1] / k
    vx, vy = x0 - (vw - w) / 2, y0 - (vh - h) / 2
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{f(vx)} {f(vy)} {f(vw)} {f(vh)}">'
           f'{mono_svg(parts, fg)}</svg>')
    big = rsvg(svg, box[0] * scale * ss, box[1] * scale * ss)
    return big.resize((box[0] * scale, box[1] * scale), Image.BOX)


def uri(img):
    buf = io.BytesIO(); img.save(buf, "PNG"); return "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()


def on(img, bg):
    base = Image.new("RGBA", img.size, bg); base.alpha_composite(img); return base


def zoom(img, bg, n):
    return M.zoom(img, bg, n)


BAR_L, BAR_D = M.BARS["mac light"], M.BARS["mac dark"]


def state_glyphs(bar):
    return [M.glyph("mac", st, bar, False, 1) for st in ("listening", "writing", "needs")]


CSS = """
:root { --ink:#161616; --page:#FBFAF6; --grey:#6B6962; }
* { box-sizing: border-box; }
body { margin: 0; background: var(--page); color: var(--ink); font: 400 14px/20px -apple-system, "SF Pro Text", system-ui, sans-serif; }
.wrap { padding: 40px 40px 48px; width: 1600px; }
h1 { font: 800 40px/44px -apple-system, system-ui; letter-spacing: -.02em; margin: 0 0 6px; }
.sub { color: var(--grey); margin: 0 0 28px; }
.head, .row { display: grid; grid-template-columns: 210px 200px 200px 150px 100px 300px 350px; gap: 14px; align-items: center; }
.head { font: 700 12px/16px system-ui; color: var(--grey); padding: 0 0 8px; border-bottom: 1.5px solid var(--ink); }
.row { padding: 14px 0; border-bottom: 1px solid #E6E3DA; }
.name b { display: block; font: 800 20px/24px system-ui; letter-spacing: -.01em; }
.name span { display: block; color: var(--grey); font-size: 13px; line-height: 18px; margin-top: 4px; }
.name i { font-style: normal; font: 700 12px/16px system-ui; color: #B02A1A; }
.wall { display: grid; place-items: center; border-radius: 14px; height: 200px; }
.wl { background: linear-gradient(170deg, #EFEBE2, #DCD6C9); }
.wd { background: linear-gradient(170deg, #34332F, #121211); }
.pair { display: grid; gap: 10px; }
.pair .wall { height: 95px; }
.small { display: grid; gap: 10px; justify-items: center; }
.small .wall { height: 60px; width: 100%; }
.bars { display: grid; gap: 8px; }
.bar { height: 24px; border-radius: 6px; display: flex; align-items: center; gap: 14px; padding: 0 12px; }
.bar img { image-rendering: pixelated; display: block; }
.bar .me { outline: 1px dashed rgba(224,58,38,.0); }
.z { display: flex; gap: 10px; align-items: center; }
.z img { image-rendering: pixelated; display: block; border-radius: 3px; }
.cap { font: 600 11px/14px system-ui; color: var(--grey); }
"""


def sheet():
    rows = []
    for i, (name, idea, fn) in enumerate(CANDS):
        parts = fn()
        L = lambda px, look="default": uri(rsvg(icon_svg(parts, px, look), px, px))
        ml1, md1 = menubar(parts, INK), menubar(parts, PAGE)
        ml2, md2 = menubar(parts, INK, 2), menubar(parts, PAGE, 2)
        sl, sd = state_glyphs("mac light"), state_glyphs("mac dark")
        img = lambda a, b=None: f'<img src="{uri(a)}" {f"srcset=\"{uri(a)} 1x, {uri(b)} 2x\"" if b else ""} width="{a.width}" height="{a.height}">'
        barL = f'<div class="bar" style="background:{BAR_L}">{img(ml1)}' + "".join(img(s) for s in sl) + '<span class="cap">1x</span></div>'
        barL2 = f'<div class="bar" style="background:{BAR_L}">{img(ml1, ml2)}' + "".join(img(s, M.glyph("mac", st, "mac light", False, 2)) for s, st in zip(sl, ("listening", "writing", "needs"))) + '<span class="cap">2x</span></div>'
        barD = f'<div class="bar" style="background:{BAR_D}">{img(md1)}' + "".join(img(s) for s in sd) + '<span class="cap" style="color:#999">1x</span></div>'
        zl, zd = zoom(ml1, BAR_L, 6), zoom(md1, BAR_D, 6)
        zs = zoom(M.glyph("mac", "listening", "mac light", False, 1), BAR_L, 6)
        rows.append(f'''<div class="row">
<div class="name"><i>{chr(65 + i)}</i><b>{name}</b><span>{idea}</span></div>
<div class="wall wl"><img src="{L(180)}" width="180" height="180"></div>
<div class="wall wd"><img src="{L(180, 'dark')}" width="180" height="180"></div>
<div class="pair"><div class="wall wl" style="display:flex;justify-content:center;gap:12px"><img src="{L(60)}" width="60" height="60"><img src="{L(29)}" width="29" height="29"></div>
<div class="wall wd" style="display:flex;justify-content:center;gap:12px"><img src="{L(60, 'dark')}" width="60" height="60"><img src="{L(60, 'tinted')}" width="60" height="60"></div></div>
<div class="small"><span class="cap">29 light, dark</span><div class="wall wl"><img src="{L(29)}" width="29" height="29"></div><div class="wall wd"><img src="{L(29, 'dark')}" width="29" height="29"></div></div>
<div class="bars">{barL}{barL2}{barD}</div>
<div class="z">{img(zl)}{img(zs)}{img(zd)}</div>
</div>''')
    head = ('<div class="head"><span>idea</span><span>180, light wall</span><span>180, dark</span><span>60 and 29; dark and one colour</span>'
            '<span>29</span><span>menu bar: ready, then listening, writing, needs</span><span>16 pt enlarged: ready, listening, ready dark</span></div>')
    html = (f'<!doctype html><meta charset="utf-8"><style>{CSS}</style><div class="wrap"><h1>marks v3: twenty ideas</h1>'
            f'<p class="sub">Every candidate from the Bauspiel kit, at the sizes it must hold. Round one: vectors left to the rasteriser; the finalists get their own pixels.</p>'
            f'{head}{"".join(rows)}</div>')
    (HERE / "sheet.html").write_text(html)


if __name__ == "__main__":
    sheet()
    print("wrote", HERE / "sheet.html")
