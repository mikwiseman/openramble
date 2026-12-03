#!/usr/bin/env python3
"""Bench: the bubble's tail, joined properly."""
import pathlib, sys, math
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from shapes import *
import marks as M

C = 512

def voice(R, cy, seam, tip, a_up, fillet=28, p=12, to_seam=True, a_low=None, steps=200):
    """the voice half with a tail: the arc from the seam's top round to angle a_up, out to the tip, and back to the
    seam's bottom corner (or to the circle again at a_low)"""
    xs = C - seam / 2
    s = math.sqrt(R * R - (seam / 2) ** 2)
    a_top = math.degrees(math.atan2(-s, -seam / 2)) % 360          # about 266
    pts, rad = [(xs, cy - s)], [p]
    n = int((a_top - a_up) / 1.5)
    for k in range(1, n):
        a = math.radians(a_top - (a_top - a_up) * k / n)
        pts.append((C + R * math.cos(a), cy + R * math.sin(a))); rad.append(0)
    a = math.radians(a_up)
    pts.append((C + R * math.cos(a), cy + R * math.sin(a))); rad.append(fillet)
    pts.append(tip); rad.append(14)
    if to_seam:
        pts.append((xs, cy + s)); rad.append(p)
    else:
        a = math.radians(a_low)
        pts.append((C + R * math.cos(a), cy + R * math.sin(a))); rad.append(fillet)
        a_bot = math.degrees(math.atan2(s, -seam / 2))
        n = int((a_low - a_bot) / 1.5)
        for k in range(1, n):
            a2 = math.radians(a_low - (a_low - a_bot) * k / n)
            pts.append((C + R * math.cos(a2), cy + R * math.sin(a2))); rad.append(0)
        pts.append((xs, cy + s)); rad.append(p)
    return M.rpoly(pts, rad)

def bubble(R=288, cy=476, seam=40, gap=40, tip=(238, 852), a_up=160, **kw):
    out = [("voice", voice(R, cy, seam, tip, a_up, **kw))]
    return out + [("words", line_slice(C, cy, R, C + seam / 2, y0, y1, 12)) for y0, y1 in M.even_bands(cy, R, gap)]

VARIANTS = [
    ("now", None),
    ("to seam, up 160", dict()),
    ("to seam, up 150, tip 250/850", dict(tip=(250, 850), a_up=150)),
    ("to seam, tip 280/860", dict(tip=(280, 860), a_up=155)),
    ("fillet both 150/112", dict(to_seam=False, a_up=150, a_low=112, tip=(262, 850))),
    ("fillet both 146/118", dict(to_seam=False, a_up=146, a_low=118, tip=(270, 846))),
    ("R296 cy480 to seam", dict(R=296, cy=480, tip=(232, 866), a_up=158)),
    ("down tail 132/100", dict(to_seam=False, a_up=132, a_low=100, tip=(330, 880))),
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
    return f'<svg viewBox="196 180 680 680" width="{px}" height="{px}" fill="currentColor">{body}</svg>'

cells = ""
for name, kw in VARIANTS:
    L = M.bubble_1024() if kw is None else bubble(**kw)
    cells += (f'<div class=c><b>{name}</b>{svg(L, 220)}<span class=r>{svg(L, 60)}{svg(L, 29)}{svg(L, 16)}</span>'
              f'<span class=r>{mono(L, 64)}{mono(L, 32)}{mono(L, 16)}</span></div>')
html = f"""<!doctype html><meta charset=utf-8><style>
body{{margin:0;background:#D9D4C8;font:600 12px/1.3 -apple-system,system-ui;color:#161616;padding:24px}}
.g{{display:grid;grid-template-columns:repeat(4,1fr);gap:28px 20px}} .c{{display:grid;gap:10px;justify-items:start}}
.r{{display:flex;gap:10px;align-items:flex-end;padding:8px;border-radius:8px}} svg{{display:block}}
</style><div class=g>{cells}</div>"""
(pathlib.Path(__file__).parent / "bubble.html").write_text(html)
