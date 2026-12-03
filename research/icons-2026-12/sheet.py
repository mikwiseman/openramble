#!/usr/bin/env python3
"""A sheet per direction, for the critics: the app icon in every look and on every platform, the menu bar and tray at
true pixels, the signs, the 30 tools at 24 and 16, on page and on ink.

    python3 sheet.py            writes out/sheet-<mark>-<hand>.html and photographs each at 1x and 2x
"""
import pathlib, subprocess, sys
import family as F

HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE / "out"
DIRECTIONS = [("disc", "block"), ("disc", "line"), ("bubble", "line"), ("ramble", "line"), ("halves", "block")]

PAGE_CSS = """
body{margin:0;background:#FBFAF6;color:#161616;font:400 14px/20px var(--text)}
h1{font:800 30px/34px var(--face);margin:0 0 4px} h2{font:700 13px/18px var(--face);margin:0 0 14px;color:var(--grey)}
.top{padding:32px 40px 8px;display:grid;gap:30px}
.band{padding:28px 40px 34px;display:grid;gap:30px;background:var(--page);color:var(--ink)}
.cols{display:grid;grid-template-columns:auto auto;gap:36px 56px;justify-content:start;align-items:start}
"""


def sheet(mark, hand):
    top = (f'<div class="top"><div><h1>{mark} + {hand}</h1></div>'
           f'<div><h2>app icon</h2>{F.part_icon(mark)}</div>'
           f'<div><h2>on each platform</h2>{F.part_platforms(mark)}</div>'
           f'<div><h2>menu bar and tray, true pixels</h2>{F.part_menubar(mark)}</div></div>')
    bands = ""
    for theme in ("", "dark"):
        bands += (f'<div class="band {theme}"><div><h2>the mark alone</h2>{F.part_bare(mark, theme == "dark")}</div>'
                  f'<div><h2>signs</h2>{F.part_signs()}</div><div><h2>tools, 24 and 16</h2>{F.part_tools(hand)}</div></div>')
    return (f'<!doctype html><meta charset=utf-8><title>{mark} + {hand}</title>'
            '<link rel="preconnect" href="https://fonts.googleapis.com"><link href="https://fonts.googleapis.com/css2?family=Geologica:wght,CRSV@700..800,1&display=swap" rel="stylesheet">'
            f'<style>{F.CSS}{PAGE_CSS}</style>{top}{bands}')


def main():
    OUT.mkdir(exist_ok=True)
    jobs = []
    for mark, hand in DIRECTIONS:
        p = OUT / f"sheet-{mark}-{hand}.html"
        p.write_text(sheet(mark, hand))
        for s in (1, 2):
            jobs.append(subprocess.Popen([str(HERE / "shot.sh"), str(p), str(OUT / f"sheet-{mark}-{hand}@{s}x.png"), "1280", "2080", str(s)]))
    for j in jobs:
        j.wait()
    print("sheets:", len(DIRECTIONS))


if __name__ == "__main__":
    main()
