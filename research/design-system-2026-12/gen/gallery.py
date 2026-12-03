#!/usr/bin/env python3
"""Build site/index.html and site/img/* from out/*/*.png.

The page follows the Artifact page contract (no doctype, html, head or body
tags), and also opens as a plain local file.
"""
import html
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from directions import D, ROOT  # noqa: E402

SHEETS = [
    ("3-iphone", "iPhone"),
    ("1-foundations", "Foundations"),
    ("2-components", "Components"),
    ("4-mac-desktop", "Mac"),
    ("5-mac-windows", "Setup and settings"),
    ("6-icons", "Icons"),
]
WIDE = {"3-iphone", "6-icons"}
# SINCE=<path>: show only sheets drawn after that path was last changed (a redraw in progress).
SINCE = Path(os.environ["SINCE"]).stat().st_mtime if os.environ.get("SINCE") else None


def convert():
    """PNG to JPEG, only when the PNG is newer."""
    made = {}
    for d in D:
        src_dir = ROOT / "out" / d["slug"]
        dst_dir = ROOT / "site" / "img" / d["slug"]
        dst_dir.mkdir(parents=True, exist_ok=True)
        for name, _ in SHEETS:
            src = src_dir / f"{name}.png"
            if not src.exists() or (SINCE and src.stat().st_mtime < SINCE):
                continue
            dst = dst_dir / f"{name}.jpg"
            if not dst.exists() or dst.stat().st_mtime < src.stat().st_mtime:
                subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "88",
                                str(src), "--out", str(dst)], check=True, capture_output=True)
            made[(d["slug"], name)] = f"img/{d['slug']}/{name}.jpg"
    return made


CSS = """
/* Layout: one column. A contents list of ten, then ten numbered directions, each a name,
   one line, and six sheets: the iPhone sheet wide, four in a two-by-two grid, the icons sheet wide. */
:root {
  --paper: #F6F4EE; --ink: #121212; --quiet: #86837B; --rule: #121212; --soft: #E7E3DA;
  --red: #E1251B; --blue: #1F3FBF; --yellow: #F6C400;
  --face: 'Jost', 'Futura', 'Avenir Next', 'Century Gothic', system-ui, sans-serif;
  color-scheme: light;
}
* { box-sizing: border-box; }
[hidden] { display: none !important; }
body { background: var(--paper); color: var(--ink); font-family: var(--face); font-size: 17px; line-height: 1.45;
  -webkit-font-smoothing: antialiased; }
.page { max-width: 1320px; margin: 0 auto; padding-block: 56px 120px;
  padding-left: max(20px, env(safe-area-inset-left, 0px)); padding-right: max(20px, env(safe-area-inset-right, 0px)); }
a { color: inherit; text-decoration: none; }
.top { display: grid; grid-template-columns: minmax(0, 1fr); gap: 28px; padding-bottom: 56px; }
.mark { display: flex; gap: 10px; align-items: center; font-size: 14px; letter-spacing: .04em; color: var(--quiet); }
.mark i { display: block; width: 14px; height: 14px; }
.mark .c { background: var(--red); border-radius: 50%; }
.mark .s { background: var(--blue); }
.mark .t { width: 0; height: 0; border-left: 8px solid transparent; border-right: 8px solid transparent;
  border-bottom: 14px solid var(--yellow); }
h1 { font-weight: 400; font-size: clamp(44px, 9vw, 132px); line-height: .92; letter-spacing: -.035em; margin: 0;
  text-wrap: balance; }
.lede { max-width: 34em; font-size: clamp(17px, 1.6vw, 21px); color: var(--ink); margin: 0; }
.index { list-style: none; margin: 0; padding: 0; display: grid; grid-template-columns: repeat(5, minmax(0, 1fr));
  border-top: 2px solid var(--rule); }
.index li { min-width: 0; border-bottom: 1px solid var(--rule); }
.index a { display: grid; gap: 2px; padding: 14px 12px 16px 0; min-width: 0; }
.index a:hover .n, .index a:focus-visible .n { color: var(--red); }
.index .n { font-size: 13px; color: var(--quiet); font-variant-numeric: tabular-nums; }
.index .name { font-size: clamp(18px, 2vw, 26px); letter-spacing: -.01em; overflow-wrap: anywhere; }
section { padding-top: 72px; scroll-margin-top: 8px; }
.head { display: grid; grid-template-columns: auto minmax(0, 1fr); column-gap: 28px; align-items: end;
  border-top: 2px solid var(--rule); padding: 18px 0 26px; }
.head .n { font-size: clamp(56px, 9vw, 120px); line-height: .8; letter-spacing: -.04em; font-weight: 300;
  font-variant-numeric: tabular-nums; }
.head h2 { font-weight: 500; font-size: clamp(26px, 3.4vw, 44px); line-height: 1; margin: 0 0 8px; letter-spacing: -.02em; }
.head p { margin: 0; color: var(--quiet); font-size: clamp(16px, 1.5vw, 20px); }
.sheets { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 14px; }
figure { margin: 0; min-width: 0; }
figure.wide { grid-column: 1 / -1; }
figure button { display: block; width: 100%; padding: 0; border: 0; background: var(--soft); cursor: zoom-in;
  aspect-ratio: 3 / 2; overflow: hidden; }
figure button:focus-visible, .index a:focus-visible, .box button:focus-visible { outline: 3px solid var(--blue); outline-offset: 2px; }
figure img { display: block; width: 100%; height: 100%; object-fit: cover; max-width: 100%; }
figcaption { font-size: 13px; letter-spacing: .04em; color: var(--quiet); padding: 8px 0 6px; text-transform: lowercase; }
.box { position: fixed; inset: 0; background: rgba(12, 12, 12, .94); display: grid; grid-template-rows: auto minmax(0, 1fr);
  z-index: 20; padding: max(12px, env(safe-area-inset-top, 0px)) max(12px, env(safe-area-inset-right, 0px))
  max(12px, env(safe-area-inset-bottom, 0px)) max(12px, env(safe-area-inset-left, 0px)); }
.box .bar { display: flex; justify-content: space-between; align-items: center; gap: 12px; color: #F6F4EE;
  font-size: 15px; padding: 4px 4px 12px; }
.box .bar span { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.box .keys { display: flex; gap: 6px; flex: none; }
.box button { font: inherit; color: #F6F4EE; background: transparent; border: 1.5px solid #F6F4EE; min-width: 44px;
  height: 40px; padding: 0 12px; cursor: pointer; }
.box button:hover { background: #F6F4EE; color: #121212; }
.box .stage { min-height: 0; position: relative; }
.box img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: contain; display: block; }
@media (max-width: 760px) {
  .index { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .sheets { grid-template-columns: minmax(0, 1fr); }
  .head { grid-template-columns: minmax(0, 1fr); row-gap: 14px; }
  section { padding-top: 48px; }
}
@media (prefers-reduced-motion: no-preference) { html { scroll-behavior: smooth; } }
"""

JS = """
(function () {
  var shots = Array.prototype.slice.call(document.querySelectorAll('figure button'));
  var box = document.getElementById('box'), img = document.getElementById('box-img'), cap = document.getElementById('box-cap');
  var at = -1, last = null;
  function show(i) {
    at = (i + shots.length) % shots.length;
    var b = shots[at];
    img.src = b.dataset.full; img.alt = b.dataset.cap; cap.textContent = b.dataset.cap;
  }
  function open(i) { last = shots[i]; show(i); box.hidden = false; document.getElementById('box-close').focus(); }
  function close() { box.hidden = true; img.removeAttribute('src'); if (last) last.focus(); }
  shots.forEach(function (b, i) { b.addEventListener('click', function () { open(i); }); });
  document.getElementById('box-prev').addEventListener('click', function () { show(at - 1); });
  document.getElementById('box-next').addEventListener('click', function () { show(at + 1); });
  document.getElementById('box-close').addEventListener('click', close);
  box.addEventListener('click', function (e) { if (e.target === box || e.target === img || e.target.classList.contains('stage')) close(); });
  document.addEventListener('keydown', function (e) {
    if (box.hidden) return;
    if (e.key === 'Escape') close();
    else if (e.key === 'ArrowLeft') show(at - 1);
    else if (e.key === 'ArrowRight') show(at + 1);
  });
})();
"""


def build(made):
    e = html.escape
    shown = [d for d in D if any((d["slug"], n) in made for n, _ in SHEETS)]
    parts = [
        "<title>OpenRamble Bauhaus Systems</title>",
        '<meta name="claude:viewport-fit-sides" content="cover">',
        '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Jost:wght@300;400;500&display=swap">',
        f"<style>{CSS}</style>",
        '<div class="page">',
        '<header class="top">',
        '<div class="mark"><i class="c"></i><i class="s"></i><i class="t"></i><span>OpenRamble design system · second pass</span></div>',
        f"<h1>{len(shown)} ways to be Bauhaus</h1>",
        ('<p class="lede">Second pass, still drawing: %d of %d sheets so far. Reload in a few minutes.</p>'
         % (len(made), 6 * len(D))) if SINCE else
        '<p class="lede">The same screens, drawn in ten systems. Pick one, or two to cross.</p>',
        '<ol class="index">',
    ]
    for d in shown:
        num = d["slug"][:2]
        anchor = "d" + num
        parts.append(f'<li><a href="#{anchor}"><span class="n">{num}</span>'
                     f'<span class="name">{e(d["name"])}</span></a></li>')
    parts.append("</ol></header>")
    for d in shown:
        num = d["slug"][:2]
        parts.append(f'<section id="d{num}"><div class="head"><div class="n">{num}</div>'
                     f'<div><h2>{e(d["name"])}</h2><p>{e(d["idea"])}</p></div></div><div class="sheets">')
        for name, label in SHEETS:
            src = made.get((d["slug"], name))
            if not src:
                continue
            cap = f'{num} {d["name"]} · {label}'
            cls = ' class="wide"' if name in WIDE else ""
            parts.append(f'<figure{cls}><button type="button" data-full="{src}" data-cap="{e(cap)}" '
                         f'aria-label="Enlarge: {e(cap)}"><img src="{src}" alt="{e(cap)}" loading="lazy" '
                         f'width="1536" height="1024"></button><figcaption>{e(label)}</figcaption></figure>')
        parts.append("</div></section>")
    parts.append("</div>")
    parts.append('<div class="box" id="box" hidden><div class="bar"><span id="box-cap"></span><div class="keys">'
                 '<button type="button" id="box-prev" aria-label="Previous sheet">←</button>'
                 '<button type="button" id="box-next" aria-label="Next sheet">→</button>'
                 '<button type="button" id="box-close" aria-label="Close">Close</button></div></div>'
                 '<div class="stage"><img id="box-img" alt=""></div></div>')
    parts.append(f"<script>{JS}</script>")
    # Character references, so the page reads the same whatever charset it is served with.
    page = "\n".join(parts).encode("ascii", "xmlcharrefreplace").decode()
    (ROOT / "site" / "index.html").write_text(page)
    return shown


if __name__ == "__main__":
    made = convert()
    shown = build(made)
    print(len(made), "sheets,", len(shown), "directions ->", ROOT / "site" / "index.html")
