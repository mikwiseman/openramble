#!/usr/bin/env python3
"""Bench: the disc in the menu bar, 16 against 14 points, three lines against four, a short last line."""
import pathlib, sys, math
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from shapes import *
import marks as M

def pts(cx, cy, R, x0, y0, x1, y1):
    d = clip_disc_rect(cx, cy, R, x0, y0, x1, y1, 360)
    return d

def disc(R, bands, seam=1, short=None, c=9):
    out = [voice_half(c, 8, R, c - seam, 0)]
    for i, (y0, y1) in enumerate(bands):
        if short and i == len(bands) - 1:
            out.append(pts(c, 8, R, c + seam, y0, c + short, y1))
        else:
            out.append(line_slice(c, 8, R, c + seam, y0, y1, 0))
    return out

V = [
    ("today R8", disc(8, [(0, 4), (6, 10), (12, 16)])),
    ("R8 short", disc(8, [(0, 4), (6, 10), (12, 16)], short=5)),
    ("R7 3,4,3", disc(7, [(1, 4), (6, 10), (12, 15)])),
    ("R7 short", disc(7, [(1, 4), (6, 10), (12, 15)], short=4)),
    ("R7 four", disc(7, [(1, 3), (5, 7), (9, 11), (13, 15)])),
    ("R7 four short", disc(7, [(1, 3), (5, 7), (9, 11), (13, 15)], short=4)),
    ("R8 four", disc(8, [(0, 2.5), (4.5, 7), (9, 11.5), (13.5, 16)])),
    ("R7 5,4,5 gaps 1", disc(7, [(1, 5), (6, 10), (11, 15)])),
]
# rough neighbours, to judge weight: a magnifier, a battery, a switch pair
NEIGH = ('<svg viewBox="0 0 18 16" width="18" height="16"><circle cx="8" cy="7" r="5" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M11.6 10.6L15.5 14.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg>'
         '<svg viewBox="0 0 26 16" width="26" height="16"><rect x=".75" y="3.25" width="21.5" height="9.5" rx="2.6" fill="none" stroke="currentColor" stroke-opacity=".5" stroke-width="1"/><rect x="2.2" y="4.7" width="15" height="6.6" rx="1.4" fill="currentColor"/><rect x="23.4" y="6" width="1.6" height="4" rx=".8" fill="currentColor" fill-opacity=".5"/></svg>'
         '<svg viewBox="0 0 18 16" width="18" height="16"><rect x="1" y="2" width="16" height="5" rx="2.5" fill="currentColor"/><rect x="1.7" y="9.7" width="14.6" height="4.6" rx="2.3" fill="none" stroke="currentColor" stroke-width="1.4"/></svg>')

def g(paths):
    return '<svg viewBox="0 0 18 16" width="18" height="16">' + "".join(f'<path d="{d}" fill="currentColor"/>' for d in paths) + "</svg>"

rows = ""
for theme, bg, fg in (("l", "#E6E3DC", "#161616"), ("d", "#2B2A2D", "#FBFAF6")):
    rows += f'<div class="bar" style="background:{bg};color:{fg}">' + "".join(f'<span>{NEIGH}{g(p)}</span>' for n, p in V) + "</div>"
names = "".join(f"<span>{n}</span>" for n, p in V)
html = f"""<!doctype html><meta charset=utf-8><style>
body{{margin:0;background:#FBFAF6;font:600 11px/1.3 -apple-system,system-ui}}
.bar{{display:grid;grid-template-columns:repeat(8,110px);height:24px;align-items:center}} .bar span{{display:flex;gap:12px;align-items:center;padding-left:8px}}
.n{{display:grid;grid-template-columns:repeat(8,110px)}} .n span{{padding-left:8px}} svg{{display:block}}
</style>{rows}<div class=n>{names}</div>"""
(pathlib.Path(__file__).parent / "menubar.html").write_text(html)
