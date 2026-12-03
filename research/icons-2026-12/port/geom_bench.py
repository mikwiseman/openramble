"""Compare ways to snap the disc at small sizes: true size on a light and a dark bar, and enlarged."""
import sys, importlib.util, pathlib
from PIL import Image
spec = importlib.util.spec_from_file_location("mk", pathlib.Path(__file__).resolve().parents[3] / "design/marks/make.py")
mk = importlib.util.module_from_spec(spec); spec.loader.exec_module(mk)
shipped = mk.disc_geom

def variant(mode):
    def geom(t):
        if not t.snap: return shipped(t)
        D0 = mk.DISC; n = D0["lines"]
        k = t.k * mk.boost(t.S)
        R, g, p = D0["R"] * k, D0["gap"] * k, D0["round"] * k
        cx, cy = t.X(512), t.Y(512)
        g = max(1, round(g)); D = round(2 * R)
        if mode == "two" and D >= 10: g = max(g, 2)
        if (D - g) % 2: D += 1 if 2 * R >= D else -1          # both halves the same whole number of pixels
        R = D / 2
        top = round(cy - R); cy = top + R
        a0 = round(cx - g / 2); cx = a0 + g / 2
        h, extra = divmod(D - (n - 1) * g, n)
        hs = [h] * n
        if extra == 1: hs[n // 2] += 1
        elif extra == 2: hs[0] += 1; hs[-1] += 1
        if p < 0.5: p = 0
        bands, y = [], top
        for h in hs:
            bands.append((y, y + h)); y += h + g
        return dict(cx=cx, cy=cy, R=R, a0=cx - g / 2, a1=cx + g / 2, bands=bands, p=p)
    return geom

SIZES = [(16, False), (20, False), (24, False), (32, False), (40, False), (48, False), (16, True), (32, True), (64, True)]
Z = 6
def strip(geom, bg):
    mk.disc_geom = geom
    ims = [mk.app_icon(px, mac=mac) for px, mac in SIZES]
    W = sum(i.width + 10 for i in ims) + 10
    one = Image.new("RGBA", (W, 72), bg); x = 10
    for i in ims:
        one.alpha_composite(i, (x, 4)); x += i.width + 10
    return one
rows = []
for name, geom in (("shipped", shipped), ("parity", variant("parity")), ("two", variant("two"))):
    for bg in ("#EEF1F5", "#202124"):
        rows.append(strip(geom, bg))
W = rows[0].width; one = Image.new("RGBA", (W, sum(r.height for r in rows)), "#fff"); y = 0
for r in rows: one.alpha_composite(r, (0, y)); y += r.height
one.save("port/geom-1x.png")
# enlarged, light only, the three smallest desktop sizes and the Mac 16 and 32
big = []
for name, geom in (("shipped", shipped), ("parity", variant("parity")), ("two", variant("two"))):
    mk.disc_geom = geom
    ims = [mk.app_icon(px, mac=mac) for px, mac in ((16, False), (20, False), (24, False), (32, False), (16, True), (32, True))]
    row = Image.new("RGBA", (sum(i.width * Z + 12 for i in ims), 32 * Z + 8), "#8AA0B8"); x = 0
    for i in ims:
        b = i.resize((i.width * Z, i.height * Z), Image.NEAREST); row.alpha_composite(b, (x, 0)); x += b.width + 12
    big.append(row)
out = Image.new("RGBA", (big[0].width, sum(b.height for b in big)), "#fff"); y = 0
for b in big: out.alpha_composite(b, (0, y)); y += b.height
out.save("port/geom-big.png"); print(one.size, out.size)
