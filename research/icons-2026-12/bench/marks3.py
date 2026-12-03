#!/usr/bin/env python3
"""Bench: the four disc marks after the review, large and at true small sizes."""
import pathlib, sys
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import marks as M
from shapes import INK, PAGE, RED, DRED
names = [k for k, _ in M.MARK_NAMES]
big = "".join(f'<div class=c><b>{m}</b>{M.icon(m, 240)}</div>' for m in names)
small = ""
for m in names:
    small += ('<div class=s>' + "".join(M.icon(m, px) for px in (60, 32, 29, 16))
              + '</div><div class="s d">' + "".join(M.icon(m, px, "dark") for px in (60, 32, 29, 16)) + "</div>")
bare = ""
for m in names:
    bare += ('<div class=s>' + "".join(M.bare(m, px) for px in (32, 24, 20, 16)) + "".join(M.bare(m, px, INK) for px in (32, 24, 16))
             + M.glyph(m, "ready", "mac", INK) + M.glyph(m, "ready", "tray", INK) + '</div>'
             '<div class="s d">' + "".join(M.bare(m, px, pal={"voice": DRED, "words": PAGE}) for px in (32, 24, 20, 16))
             + M.glyph(m, "ready", "mac", PAGE) + M.glyph(m, "ready", "tray", PAGE)
             + "".join(M.glyph(m, st, "mac", PAGE, True, True) for st in M.STATES[1:]) + "</div>")
html = f"""<!doctype html><meta charset=utf-8><style>
body{{margin:0;background:#D9D4C8;font:600 12px/1.3 -apple-system,system-ui;color:#161616}}
.g{{display:grid;grid-template-columns:repeat(4,250px);gap:10px;padding:10px}} .c{{display:grid;gap:6px}}
.r{{display:grid;grid-template-columns:repeat(8,125px);padding:0 10px}} .s{{display:flex;gap:6px;align-items:flex-end;height:64px;padding:2px}} .d{{background:#26242B}} svg{{display:block}}
</style><div class=g>{big}</div><div class=r>{small}</div><div class=r>{bare}</div>"""
(pathlib.Path(__file__).parent / "marks3.html").write_text(html)
