#!/usr/bin/env python3
"""Bench 1: mark ideas as app icons and menu bar glyphs. Not shown to anyone; it only tells me which marks deserve
a family. Each idea returns [(role, path)] on a 1024 canvas, role red or ink.

    python3 bench/marks.py && ./shot.sh bench/marks.html bench/marks.png 1500 1900 1
"""
import pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))
from shapes import *

HERE = pathlib.Path(__file__).resolve().parent
C = 512


def disc(R=304, gap=40, n=3, p=12):
    top = C - R
    h = (2 * R - (n - 1) * gap) / n
    out = [("red", voice_half(C, C, R, C - gap / 2, p))]
    y = top
    for _ in range(n):
        out.append(("ink", line_slice(C, C, R, C + gap / 2, y, y + h, p))); y += h + gap
    return out


def ramble(n=3, s=96, bars=2):
    W = 608; x0 = C - W / 2
    r = (W - s) / (2 * n)
    wh = 2 * r + s
    gap = 64
    H = wh + bars * (gap + s)
    y0 = C - H / 2
    out = [("red", wave(x0, y0 + wh / 2, r, s, n))]
    y = y0 + wh + gap
    lens = [W, W * 0.66, W * 0.4]
    for i in range(bars):
        out.append(("ink", rrect(x0, y, x0 + lens[i], y + s, 12))); y += s + gap
    return out


def ramble_tight():
    """one wave, two lines, the wave only as tall as two lines: a paragraph whose first line still wanders"""
    W, s = 592, 104; x0 = C - W / 2
    n = 4; r = (W - s) / (2 * n)
    wh = 2 * r + s
    gap = 72
    H = wh + 2 * (gap + s)
    y0 = C - H / 2
    out = [("red", wave(x0, y0 + wh / 2, r, s, n))]
    y = y0 + wh + gap
    for L in (W, W * 0.62):
        out.append(("ink", rrect(x0, y, x0 + L, y + s, 12))); y += s + gap
    return out


def halves(R=152, gap=0):
    x0 = C - 2 * R
    return [("red", sector(x0 + R, C - gap / 2, R, 0, 180, 360)), ("ink", sector(x0 + 3 * R, C + gap / 2, R, 0, 0, 180))]


def speaks():
    """the record disc and the columns of the listening sign: the two signs in one"""
    d, w, g = 272, 80, 48
    hs = (368, 240, 128)
    W = d + sum(w + g for _ in hs)
    x = C - W / 2
    out = [("red", circle(x + d / 2, C, d / 2))]
    x += d + g
    for h in hs:
        out.append(("ink", rrect(x, C - h / 2, x + w, C + h / 2, 12))); x += w + g
    return out


def initial():
    """a paragraph whose first letter is the red disc"""
    W, s, g = 592, 92, 56; d = 2 * s + g
    x0, y0 = C - W / 2, C - (4 * s + 3 * g) / 2
    out = [("red", circle(x0 + d / 2, y0 + d / 2, d / 2))]
    for i, (xa, xb) in enumerate(((d + g, W), (d + g, W), (0, W), (0, W * 0.6))):
        y = y0 + i * (s + g)
        out.append(("ink", rrect(x0 + xa, y, x0 + xb, y + s, 12)))
    return out


def megaphone():
    """the red half and three lines that leave it: not clipped by the circle"""
    R, gap, s = 288, 40, 128
    g2 = (2 * R - 3 * s) / 2
    x0 = C - (R + gap + 288) / 2 + R
    out = [("red", voice_half(x0, C, R, x0, 12))]
    for i, L in enumerate((288, 288, 176)):
        y = C - R + i * (s + g2)
        out.append(("ink", rrect(x0 + gap, y, x0 + gap + L, y + s, 12)))
    return out


def dome():
    """the disc turned: your voice above the line, the lines below"""
    R, gap = 304, 40
    out = [("red", clip_disc_rect(C, C, R, 0, 0, 1024, C - gap / 2))]
    h = (R - gap / 2 - gap) / 2
    y = C + gap / 2
    for _ in range(2):
        out.append(("ink", clip_disc_rect(C, C, R, 0, y, 1024, y + h))); y += h + gap
    return out


def cross_hatch():
    """a disc: left half standing columns (sound), right half lying lines (text)"""
    R, gap = 304, 40
    out = []
    w = (R - gap / 2 - 2 * gap) / 3
    x = C - R
    for _ in range(3):
        out.append(("red", clip_disc_rect(C, C, R, x, 0, x + w, 1024))); x += w + gap
    h = (2 * R - 2 * gap) / 3
    y = C - R
    for _ in range(3):
        out.append(("ink", clip_disc_rect(C, C, R, C + gap / 2, y, 1024, y + h))); y += h + gap
    return out


def disc_two():
    return disc(n=2)


def disc_four():
    return disc(n=4, gap=32)


def wave_disc():
    """a disc whose upper half is your voice and whose lower half is two lines, joined by one wave cut"""
    R, gap = 304, 44
    out = [("red", sector(C, C - gap / 2, R, 0, 180, 360))]
    h = (R - gap / 2 - gap) / 2
    y = C + gap / 2
    for _ in range(2):
        out.append(("ink", clip_disc_rect(C, C, R, 0, y, 1024, y + h))); y += h + gap
    return out


def point_line():
    """Punkt und Linie: the red point, and the line it becomes"""
    d, s = 288, 104
    W = 608; x0 = C - W / 2
    y = C - (d + 64 + s) / 2
    return [("red", circle(x0 + d / 2, y + d / 2, d / 2)),
            ("ink", rrect(x0 + d + 48, y + d - s, x0 + W, y + d, 12)),
            ("ink", rrect(x0, y + d + 64, x0 + W * 0.72, y + d + 64 + s, 12))]


IDEAS = [("disc", "half and lines (today)", disc), ("disc-two", "disc, two lines", disc_two), ("disc-four", "disc, four lines", disc_four),
         ("megaphone", "half, lines leave it", megaphone), ("cross", "columns | lines", cross_hatch), ("dome", "voice above, lines below", dome),
         ("ramble3", "ramble: wave, two lines", lambda: ramble(3)), ("ramble2", "ramble: one arch pair", lambda: ramble(2, 104)),
         ("ramble4", "ramble: tight wave", ramble_tight), ("halves", "halves", halves),
         ("speaks", "disc and columns", speaks), ("initial", "red initial", initial), ("point", "point and line", point_line)]


def tile(parts, px, dark=False, mono=None):
    sq = squircle(0, 0, 1024, 1024, 0.2237 * 1024)
    bg, ink, red = (INK, PAGE, DRED) if dark else (PAGE, INK, RED)
    body = f'<path d="{sq}" fill="{bg}"/>' + "".join(f'<path d="{d}" fill="{red if r == "red" else ink}"/>' for r, d in parts)
    return f'<svg viewBox="0 0 1024 1024" width="{px}" height="{px}">{body}</svg>'


def glyph(parts, px, colour):
    """the mark alone, in one colour, cropped to its 608 box plus nothing: what a menu bar gets"""
    body = "".join(f'<path d="{d}" fill="{colour}"/>' for r, d in parts)
    return f'<svg viewBox="208 208 608 608" width="{px}" height="{px}">{body}</svg>'


def main():
    rows = []
    for key, name, fn in IDEAS:
        p = fn()
        bars = "".join(
            f'<span class="bar {cls}">{glyph(p, 16, col)}<i class=sib></i><i class=sib2></i>{glyph(p, 32, col)}</span>'
            for cls, col in (("l", INK), ("d", "#fff")))
        big = f'<span class=zoom>{glyph(p, 16, INK)}</span>'
        rows.append(f'<div class=row><b>{name}</b>{tile(p, 200)}{tile(p, 200, True)}'
                    f'<span class=sm>{tile(p, 60)}{tile(p, 29)}{tile(p, 60, True)}{tile(p, 29, True)}</span>'
                    f'<span class=bars>{bars}</span>{big}</div>')
    html = f"""<!doctype html><meta charset=utf-8><title>marks bench</title>
<style>
body{{margin:24px;background:#EFECE4;font:600 13px/1.3 -apple-system,system-ui;color:#161616}}
.row{{display:flex;align-items:center;gap:18px;margin:0 0 14px}} .row b{{width:150px}}
.sm{{display:flex;align-items:flex-end;gap:10px;background:#cfc9ba;padding:14px;border-radius:12px}}
.bars{{display:grid;gap:6px}} .bar{{display:flex;align-items:center;gap:14px;padding:4px 12px;border-radius:6px;height:24px}}
.bar.l{{background:#E4E1DA}} .bar.d{{background:#2a2a2a}}
.sib{{width:16px;height:12px;border-radius:2px;background:currentColor;opacity:.75}} .sib2{{width:20px;height:10px;border-radius:3px;border:2px solid currentColor;opacity:.75;box-sizing:border-box}}
.bar.d{{color:#fff}}
.zoom svg{{width:112px;height:112px;image-rendering:pixelated}}
</style>{''.join(rows)}"""
    (HERE / "marks.html").write_text(html)


if __name__ == "__main__":
    main()
