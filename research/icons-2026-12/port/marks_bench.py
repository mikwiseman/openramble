"""Render the app icon and the menu bar pictures from a marks generator at true pixels, enlarged.
    python3 port/marks_bench.py <path to design/marks/make.py> <out.png>"""
import sys, importlib.util, pathlib
from PIL import Image
spec = importlib.util.spec_from_file_location("mk", sys.argv[1]); mk = importlib.util.module_from_spec(spec); spec.loader.exec_module(mk)
Z = 8
def big(im, z=Z): return im.resize((im.width * z, im.height * z), Image.NEAREST)
rows = []
# app icons: desktop tile, then the Mac tile
for mac in (False, True):
    ims = [mk.app_icon(px, mac=mac) for px in (16, 20, 24, 32, 40, 48, 64)]
    h = max(i.height for i in ims) * Z
    row = Image.new("RGBA", (sum(i.width * Z + 16 for i in ims), h), "#8AA0B8")
    x = 0
    for i in ims:
        b = big(i); row.alpha_composite(b, (x, 0)); x += b.width + 16
    rows.append(row)
# menu bar and tray
for kind, bars in (("mac", ("mac light", "mac dark")), ("16", ("win light", "win dark")), ("20", ("win light", "win dark")), ("24", ("win light", "win dark"))):
    for bar in bars:
        bg = "#E6E3DC" if "light" in bar else "#202124"
        ims = [mk.glyph(kind, st, bar, True, 1) for st in mk.STATE_NAMES] + [mk.glyph(kind, st, bar, False, 1) for st in mk.STATE_NAMES[1:]]
        row = Image.new("RGBA", (sum(i.width * Z + 24 for i in ims), ims[0].height * Z + 16), bg)
        x = 8
        for i in ims:
            b = big(i); row.alpha_composite(b, (x, 8)); x += b.width + 24
        rows.append(row)
W = max(r.width for r in rows); H = sum(r.height + 8 for r in rows)
out = Image.new("RGBA", (W, H), "#FFFFFF"); y = 0
for r in rows:
    out.alpha_composite(r, (0, y)); y += r.height + 8
out.save(sys.argv[2]); print(out.size)
