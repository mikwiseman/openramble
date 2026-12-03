#!/usr/bin/env python3
"""Bench: the disc with its line gaps opened, and with a short last line."""
import pathlib, sys, math
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from shapes import *
import marks as M

C = 512
def poly_pts(cx, cy, R, x0, y0, x1, y1, steps=360):
    d = clip_disc_rect(cx, cy, R, x0, y0, x1, y1, steps)
    return [tuple(map(float, p.split())) for p in d[1:-1].split("L")]

def disc(R=304, seam=40, gap=40, short=None, n=3, p=12):
    bands = M.even_bands(C, R, gap, n)
    out = [("voice", voice_half(C, C, R, C - seam / 2, p))]
    for i, (y0, y1) in enumerate(bands):
        if short and i == n - 1:
            out.append(("words", M.rpoly(poly_pts(C, C, R, C + seam / 2, y0, short, y1), p)))
        else:
            out.append(("words", line_slice(C, C, R, C + seam / 2, y0, y1, p)))
    return out

VARIANTS = [
    ("today 40/40", dict()),
    ("56/48", dict(gap=56, seam=48)),
    ("72/48", dict(gap=72, seam=48)),
    ("72/48 short", dict(gap=72, seam=48, short=700)),
    ("64/48 short 680", dict(gap=64, seam=48, short=680)),
    ("72/56 R312", dict(gap=72, seam=56, R=312)),
    ("4 lines 48", dict(gap=48, seam=48, n=4)),
    ("4 lines short", dict(gap=48, seam=48, n=4, short=690)),
]

def svg(layers, px, look="default"):
    L = M.LOOKS[look]
    body = f'<path d="{squircle(0, 0, 1024, 1024, 0.2237 * 1024)}" fill="{L["tile"]}"/>'
    by = {}
    for r, d in layers: by[r] = by.get(r, "") + d
    body += "".join(f'<path d="{d}" fill="{L["map"][r]}"/>' for r, d in by.items())
    return f'<svg viewBox="0 0 1024 1024" width="{px}" height="{px}">{body}</svg>'

def mono(layers, px):
    body = "".join(f'<path d="{d}"/>' for r, d in layers)
    return f'<svg viewBox="208 208 608 608" width="{px}" height="{px}" fill="currentColor">{body}</svg>'

cells = ""
for name, kw in VARIANTS:
    L = disc(**kw)
    cells += (f'<div class=c><b>{name}</b>{svg(L, 200)}<span class=r>{svg(L, 60)}{svg(L, 29)}{svg(L, 16)}</span>'
              f'<span class="r d">{svg(L, 60, "dark")}{svg(L, 29, "dark")}{svg(L, 16, "dark")}</span>'
              f'<span class=r>{mono(L, 64)}{mono(L, 32)}{mono(L, 16)}</span></div>')
html = f"""<!doctype html><meta charset=utf-8><style>
body{{margin:0;background:#D9D4C8;font:600 12px/1.3 -apple-system,system-ui;color:#161616;padding:24px}}
.g{{display:grid;grid-template-columns:repeat(4,1fr);gap:28px 20px}} .c{{display:grid;gap:10px;justify-items:start}}
.r{{display:flex;gap:10px;align-items:flex-end;padding:8px;border-radius:8px}} .d{{background:#26242B}} svg{{display:block}}
</style><div class=g>{cells}</div>"""
(pathlib.Path(__file__).parent / "disc.html").write_text(html)
