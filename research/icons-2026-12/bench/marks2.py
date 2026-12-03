#!/usr/bin/env python3
"""Bench 2: the disc, and what could make it more understandable or more alive. Same sheet as bench 1.

    python3 bench/marks2.py && ./shot.sh bench/marks2.html bench/marks2.png 1300 2600 1
"""
import pathlib, sys, math
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
from shapes import *
import marks as B1

HERE = pathlib.Path(__file__).resolve().parent
C = 512


def rtri(pts, r):
    """a triangle (any convex polygon) with rounded corners"""
    n = len(pts); segs = []
    for i in range(n):
        a, b, c = pts[i - 1], pts[i], pts[(i + 1) % n]
        v1 = (a[0] - b[0], a[1] - b[1]); v2 = (c[0] - b[0], c[1] - b[1])
        l1, l2 = math.hypot(*v1), math.hypot(*v2)
        u1, u2 = (v1[0] / l1, v1[1] / l1), (v2[0] / l2, v2[1] / l2)
        ang = math.acos(max(-1, min(1, u1[0] * u2[0] + u1[1] * u2[1])))
        t = min(r / math.tan(ang / 2), l1 / 2, l2 / 2); rr = t * math.tan(ang / 2)
        z = (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])
        segs.append(((b[0] + u1[0] * t, b[1] + u1[1] * t), (b[0] + u2[0] * t, b[1] + u2[1] * t), rr, 1 if z > 0 else 0))
    out = ""
    for i, (a, b, rr, sw) in enumerate(segs):
        out += ("M" if i == 0 else "L") + f"{f(a[0])} {f(a[1])}A{f(rr)} {f(rr)} 0 0 {sw} {f(b[0])} {f(b[1])}"
    return out + "Z"


def disc(R=304, gap=40, n=3, p=12, cy=C, cx=C):
    top = cy - R
    h = (2 * R - (n - 1) * gap) / n
    out = [("red", voice_half(cx, cy, R, cx - gap / 2, p))]
    y = top
    for _ in range(n):
        out.append(("ink", line_slice(cx, cy, R, cx + gap / 2, y, y + h, p))); y += h + gap
    return out


def bubble(tail="tri"):
    """the disc with a tail: a speech bubble, half said, half written"""
    R = 288; cy = C - 40; cx = C
    out = disc(R, 40, 3, 12, cy, cx)
    if tail == "tri":      # a block triangle under the red half, its upright side on the cut
        x1 = cx - 20
        out.append(("red", rtri([(x1 - 168, cy + R - 60), (x1, cy + R - 60), (x1 - 168 + 0, cy + R + 118)], 12)))
    elif tail == "left":   # the tail leaves from the lower left, as a quotation mark's does
        a = math.radians(128)
        px, py = cx + R * math.cos(a), cy + R * math.sin(a)
        out.append(("red", rtri([(px - 30, py - 110), (px + 150, py + 40), (px - 96, py + 150)], 12)))
    elif tail == "quarter":  # a quarter disc, the kit's own piece
        x1 = cx - 20
        out.append(("red", sector(x1 - 150, cy + R - 40, 150, 0, 0, 90)))
    return out


def rimmed():
    """the red half is the block you push: it stands on its darker rim"""
    R, gap, p, lift = 304, 40, 12, 44
    cy = C
    out = [("rim", voice_half(C, cy + lift / 2, R, C - gap / 2, p)), ("red", voice_half(C, cy - lift / 2, R, C - gap / 2, p))]
    h = (2 * R - 2 * gap) / 3; y = cy - R
    for _ in range(3):
        out.append(("ink", line_slice(C, cy, R, C + gap / 2, y, y + h, p))); y += h + gap
    return out


def big():
    return disc(R=352, gap=46, p=14)


def halves_big():
    R, gap = 192, 44
    x0 = C - 2 * R + 0
    return [("red", sector(x0 + R, C - gap / 2, R, 0, 180, 360)), ("ink", sector(x0 + 3 * R, C + gap / 2, R, 0, 0, 180))]


def halves_stack():
    """two half discs, one over the other, the lower one moved along: voice, then words"""
    R, gap = 224, 44
    return [("red", sector(C - R / 2, C - gap / 2, R, 0, 180, 360)), ("ink", sector(C + R / 2, C + gap / 2, R, 0, 0, 180))]


def quote():
    """one quotation mark, built from the kit: the disc and its tail. Half said, half written."""
    R = 272; cy = C - 56
    out = disc(R, 40, 3, 12, cy, C + 24)
    cx = C + 24
    # the tail of a quotation mark: a quarter ring falling from the left edge
    out.append(("red", sector(cx - 40, cy + 40, R + 0, R - 150, 90, 150)))
    return out


def thin_lines():
    """lines as thick as their gaps: more like text, less like the letter E"""
    R, n = 304, 4
    gap = 2 * R / (2 * n - 1)
    return disc(R, gap, n, 12) if False else [("red", voice_half(C, C, R, C - 20, 12))] + [
        ("ink", line_slice(C, C, R, C + 20, C - R + i * 2 * gap, C - R + i * 2 * gap + gap, 12)) for i in range(n)]


IDEAS = [("disc", "today", disc), ("big", "bigger in the tile", big), ("rim", "the red half stands on its rim", rimmed),
         ("bubble-tri", "bubble, block tail", lambda: bubble("tri")), ("bubble-left", "bubble, tail lower left", lambda: bubble("left")),
         ("bubble-q", "bubble, quarter tail", lambda: bubble("quarter")), ("quote", "quotation mark", quote),
         ("thin", "lines as thick as gaps", thin_lines), ("halves", "halves, big", halves_big), ("stack", "halves, stacked", halves_stack)]


def tile(parts, px, dark=False):
    sq = squircle(0, 0, 1024, 1024, 0.2237 * 1024)
    pal = {"ink": PAGE, "red": DRED, "rim": DRIM} if dark else {"ink": INK, "red": RED, "rim": RIM}
    body = f'<path d="{sq}" fill="{INK if dark else PAGE}"/>' + "".join(f'<path d="{d}" fill="{pal[r]}"/>' for r, d in parts)
    return f'<svg viewBox="0 0 1024 1024" width="{px}" height="{px}">{body}</svg>'


def glyph(parts, px, colour):
    body = "".join(f'<path d="{d}" fill="{colour}"/>' for r, d in parts if r != "rim")
    return f'<svg viewBox="176 176 672 672" width="{px}" height="{px}">{body}</svg>'


def main():
    rows = []
    for key, name, fn in IDEAS:
        p = fn()
        bars = "".join(
            f'<span class="bar {cls}">{glyph(p, 16, col)}<i class=sib></i><i class=sib2></i>{glyph(p, 32, col)}</span>'
            for cls, col in (("l", INK), ("d", "#fff")))
        big_ = f'<span class=zoom>{glyph(p, 16, INK)}</span>'
        rows.append(f'<div class=row><b>{name}</b>{tile(p, 220)}{tile(p, 220, True)}'
                    f'<span class=sm>{tile(p, 60)}{tile(p, 29)}{tile(p, 60, True)}{tile(p, 29, True)}</span>'
                    f'<span class=bars>{bars}</span>{big_}</div>')
    html = f"""<!doctype html><meta charset=utf-8><title>marks bench 2</title>
<style>
body{{margin:24px;background:#EFECE4;font:600 13px/1.3 -apple-system,system-ui;color:#161616}}
.row{{display:flex;align-items:center;gap:18px;margin:0 0 14px}} .row b{{width:150px}}
.sm{{display:flex;align-items:flex-end;gap:10px;background:#cfc9ba;padding:14px;border-radius:12px}}
.bars{{display:grid;gap:6px}} .bar{{display:flex;align-items:center;gap:14px;padding:4px 12px;border-radius:6px;height:24px}}
.bar.l{{background:#E4E1DA}} .bar.d{{background:#2a2a2a;color:#fff}}
.sib{{width:16px;height:12px;border-radius:2px;background:currentColor;opacity:.75}} .sib2{{width:20px;height:10px;border-radius:3px;border:2px solid currentColor;opacity:.75;box-sizing:border-box}}
.zoom svg{{width:112px;height:112px}}
</style>{''.join(rows)}"""
    (HERE / "marks2.html").write_text(html)


if __name__ == "__main__":
    main()
