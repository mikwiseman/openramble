#!/usr/bin/env python3
"""Bench: every small drawing of the four marks, for reading pixel by pixel (photograph at 1x, enlarge by point)."""
import pathlib, sys
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import marks as M
from shapes import INK, PAGE, RED, DRED
names = [k for k, _ in M.MARK_NAMES]
rows = ""
for m in names:
    dpal = {"voice": DRED, "words": PAGE}
    rows += ('<div class="r l">' + "".join(M.icon(m, px) for px in (32, 29, 16)) + "".join(M.bare(m, px) for px in (32, 24, 20, 16))
             + "".join(M.bare(m, px, INK) for px in (24, 16)) + M.glyph(m, "ready", "mac", INK) + M.glyph(m, "ready", "tray", INK)
             + "".join(M.glyph(m, st, "mac", INK) for st in M.STATES[1:]) + '</div>'
             '<div class="r d">' + "".join(M.icon(m, px, "dark") for px in (32, 29, 16)) + "".join(M.bare(m, px, pal=dpal) for px in (32, 24, 20, 16))
             + "".join(M.bare(m, px, PAGE) for px in (24, 16)) + M.glyph(m, "ready", "mac", PAGE) + M.glyph(m, "ready", "tray", PAGE)
             + "".join(M.glyph(m, st, "mac", PAGE, True, True) for st in M.STATES[1:]) + "</div>")
html = f"""<!doctype html><meta charset=utf-8><style>
body{{margin:0;background:#FBFAF6}} .r{{display:flex;gap:6px;align-items:center;height:36px;padding:0 4px;width:372px;box-sizing:border-box}}
.l{{background:#E6E3DC}} .d{{background:#2B2A2D}} svg{{display:block;flex:none}}
</style>{rows}"""
(pathlib.Path(__file__).parent / "zoom.html").write_text(html)
