#!/usr/bin/env python3
"""Build site-bauspiel/index.html and site-bauspiel/img/* from out/bauspiel/*.png.

One page for the chosen system. The page follows the Artifact page contract
(no doctype, html, head or body tags) and also opens as a plain local file.
"""
import html
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bauspiel import HERO, ROOT, S  # noqa: E402

SITE = ROOT / "site-bauspiel"
SECTIONS = ["The system", "iPhone", "Mac", "Windows and Linux"]
WIDE = {"01-foundations", "11-iphone-dictate", "20-mac-dictate", "40-windows"}


def convert():
    """PNG to JPEG, only when the PNG is newer."""
    made = {}
    dst_dir = SITE / "img"
    dst_dir.mkdir(parents=True, exist_ok=True)
    for name, *_ in S:
        src = ROOT / "out" / "bauspiel" / f"{name}.png"
        if not src.exists():
            continue
        dst = dst_dir / f"{name}.jpg"
        if not dst.exists() or dst.stat().st_mtime < src.stat().st_mtime:
            subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "88",
                            str(src), "--out", str(dst)], check=True, capture_output=True)
        made[name] = f"img/{name}.jpg"
    return made


CSS = """
/* Layout: one column on a block grid. A hero with one live record block you can press, a row of five
   signs with their meanings, then four sections of drawn sheets: the first of each wide, the rest in pairs. */
:root {
  --page: #FBFAF6; --ink: #161616; --grey: #6B6962; --quiet: #F1EEE6;
  --red: #E03A26; --rim: #B02A1A; --blue: #2456C8; --green: #2F8F5B; --yellow: #F4C21C; --edge: #161616;
  --on-ink: #FBFAF6;
  --face: 'Jost', 'Futura', 'Avenir Next', 'Century Gothic', system-ui, sans-serif;
  --u: 44px; --r: 3px;
}
@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) {
  --page: #161616; --ink: #FBFAF6; --grey: #A5A29A; --quiet: #2A2926;
  --red: #F0503A; --rim: #B93522; --blue: #4C7BEA; --green: #45AE74; --yellow: #F7CD3A; --edge: #161616;
  --on-ink: #161616; color-scheme: dark } }
:root[data-theme="dark"] {
  --page: #161616; --ink: #FBFAF6; --grey: #A5A29A; --quiet: #2A2926;
  --red: #F0503A; --rim: #B93522; --blue: #4C7BEA; --green: #45AE74; --yellow: #F7CD3A; --edge: #161616;
  --on-ink: #161616; color-scheme: dark }
* { box-sizing: border-box; }
[hidden] { display: none !important; }
body { background: var(--page); color: var(--ink); font-family: var(--face); font-size: 18px; line-height: 1.4;
  -webkit-font-smoothing: antialiased; }
.page { max-width: 1320px; margin: 0 auto; padding-block: 48px 120px;
  padding-left: max(20px, env(safe-area-inset-left, 0px)); padding-right: max(20px, env(safe-area-inset-right, 0px)); }
a { color: inherit; text-decoration: none; }
b, h1, h2, .label { font-weight: 700; }

.hero { display: grid; grid-template-columns: minmax(0, 1.1fr) minmax(0, 1fr); gap: 40px; align-items: end; }
.kicker { color: var(--grey); font-size: 15px; margin: 0 0 20px; }
h1 { font-size: clamp(64px, 12vw, 176px); line-height: .86; letter-spacing: -.045em; margin: 0; }
.motto { font-size: clamp(19px, 2vw, 26px); margin: 22px 0 0; max-width: 22em; text-wrap: balance; }

/* The live block: press the red circle, it listens; press the red square, it writes, then it is done. */
.play { display: grid; gap: 18px; justify-items: center; background: var(--quiet); border-radius: var(--r);
  padding: 28px 20px 24px; min-width: 0; }
.words { min-height: 3.1em; font-size: clamp(18px, 1.7vw, 22px); text-align: center; max-width: 21em; margin: 0; }
.words .h { color: var(--grey); }
.sky { display: flex; align-items: flex-end; justify-content: center; gap: 6px; height: 92px; width: 100%; }
.col { display: flex; flex-direction: column-reverse; gap: 4px; }
.col i { display: block; width: 22px; height: 12px; background: var(--red); border-radius: 2px;
  transform: scaleY(0); transform-origin: bottom; }
.col i.on { transform: none; }
.dots { display: flex; gap: 10px; align-items: flex-end; height: 92px; padding-bottom: 6px; }
.dots i { width: 20px; height: 20px; border-radius: 50%; background: var(--blue); }
.tick { height: 92px; display: flex; align-items: flex-end; padding-bottom: 2px; }
.tick svg { display: block; }
.rec { appearance: none; border: 0; padding: 0; cursor: pointer; width: 88px; height: 88px; border-radius: 50%;
  background: var(--red); box-shadow: 0 7px 0 var(--rim); transition: border-radius .15s, transform .12s, box-shadow .12s;
  -webkit-tap-highlight-color: transparent; }
.rec:active { transform: translateY(7px); box-shadow: 0 0 0 var(--rim); }
.rec[data-on="1"] { border-radius: var(--r); }
.rec:disabled { background: var(--grey); box-shadow: none; cursor: default; opacity: .35; }
.rec:focus-visible, .nav a:focus-visible, figure button:focus-visible, .box button:focus-visible {
  outline: 3px solid var(--blue); outline-offset: 4px; }
.state { margin: 6px 0 0; font-size: 17px; font-variant-numeric: tabular-nums; min-height: 1.4em; }
.state span { font-weight: 400; color: var(--grey); }

.signs { list-style: none; margin: 72px 0 0; padding: 0; display: grid; grid-template-columns: repeat(5, minmax(0, 1fr));
  gap: 8px; }
.signs li { background: var(--quiet); border-radius: var(--r); padding: 22px 16px 16px; display: grid; gap: 14px;
  min-width: 0; }
.signs .g { height: 52px; display: flex; align-items: flex-end; gap: 5px; }
.signs .g > * { flex: none; }
.signs p { margin: 0; font-size: 16px; color: var(--grey); }
.signs b { display: block; color: var(--ink); font-size: 19px; }
.s-rec { width: 48px; height: 48px; border-radius: 50%; background: var(--red); box-shadow: 0 4px 0 var(--rim);
  margin-bottom: 4px; }
.s-bar { width: 11px; background: var(--red); border-radius: 2px; }
.s-dot { width: 15px; height: 15px; border-radius: 50%; background: var(--blue); margin-bottom: 14px; }
.s-ink { width: 0; height: 0; border-top: 24px solid transparent; border-bottom: 24px solid transparent;
  border-left: 40px solid var(--ink); }

.nav { display: flex; flex-wrap: wrap; gap: 8px; margin: 72px 0 0; }
.nav a { background: var(--ink); color: var(--on-ink); font-weight: 700; padding: 10px 16px; border-radius: var(--r);
  font-size: 17px; }
.nav a span { font-weight: 400; opacity: .6; padding-left: 8px; font-variant-numeric: tabular-nums; }
section { padding-top: 88px; scroll-margin-top: 8px; }
h2 { font-size: clamp(36px, 5.4vw, 72px); line-height: .95; letter-spacing: -.03em; margin: 0 0 24px; }
.sheets { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px; }
figure { margin: 0; min-width: 0; }
figure.wide { grid-column: 1 / -1; }
figure button { display: block; width: 100%; padding: 0; border: 0; background: var(--quiet); cursor: zoom-in;
  aspect-ratio: 3 / 2; overflow: hidden; border-radius: var(--r); max-width: 100%; }
figure img { display: block; width: 100%; height: 100%; object-fit: cover; }
figcaption { font-size: 16px; color: var(--grey); padding: 10px 0 18px; }
.box { position: fixed; inset: 0; background: rgba(12, 12, 12, .95); display: grid; grid-template-rows: auto minmax(0, 1fr);
  z-index: 20; padding: max(12px, env(safe-area-inset-top, 0px)) max(12px, env(safe-area-inset-right, 0px))
  max(12px, env(safe-area-inset-bottom, 0px)) max(12px, env(safe-area-inset-left, 0px)); }
.box .bar { display: flex; justify-content: space-between; align-items: center; gap: 12px; color: #FBFAF6;
  font-size: 16px; padding: 4px 4px 12px; }
.box .bar span { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.box .keys { display: flex; gap: 6px; flex: none; }
.box button { font: inherit; font-weight: 700; color: #161616; background: #FBFAF6; border: 0; border-radius: 3px;
  min-width: 44px; height: 44px; padding: 0 14px; cursor: pointer; }
.box .stage { min-height: 0; position: relative; }
.box img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: contain; display: block; }
@media (max-width: 860px) {
  .hero { grid-template-columns: minmax(0, 1fr); align-items: start; }
  .signs { grid-template-columns: repeat(2, minmax(0, 1fr)); }
  .signs li:last-child { grid-column: 1 / -1; }
  .sheets { grid-template-columns: minmax(0, 1fr); }
  section { padding-top: 56px; }
}
@media (prefers-reduced-motion: no-preference) {
  html { scroll-behavior: smooth; }
  .col i { transition: transform .12s ease-out; }
  .dots i { animation: hop .9s ease-in-out infinite; }
  .dots i:nth-child(2) { animation-delay: .15s; }
  .dots i:nth-child(3) { animation-delay: .3s; }
  .tick svg { animation: drop .15s ease-out; }
}
@keyframes hop { 0%, 60%, 100% { transform: none; } 30% { transform: translateY(-12px); } }
@keyframes drop { from { transform: translateY(-14px); } to { transform: none; } }
"""

JS = """
(function () {
  var SENT = %(sent)s.split(' ');
  var rec = document.getElementById('rec'), sky = document.getElementById('sky'), dots = document.getElementById('dots'),
      tick = document.getElementById('tick'), words = document.getElementById('words'), state = document.getElementById('state');
  var COLS = 11, ROWS = 6, cols = [], level = [], timer = null, t0 = 0, mode = 'ready';
  for (var c = 0; c < COLS; c++) {
    var col = document.createElement('div'); col.className = 'col';
    for (var r = 0; r < ROWS; r++) col.appendChild(document.createElement('i'));
    sky.appendChild(col); cols.push(col); level.push(0);
  }
  function draw() {
    cols.forEach(function (col, c) {
      for (var r = 0; r < ROWS; r++) col.children[r].classList.toggle('on', r < level[c]);
    });
  }
  function say(n) {
    if (!n) { words.innerHTML = '&nbsp;'; return; }
    var done = SENT.slice(0, Math.max(0, n - 2)).join(' '), hear = SENT.slice(Math.max(0, n - 2), n).join(' ');
    words.textContent = done + (done ? ' ' : '');
    if (mode === 'listening') { var s = document.createElement('span'); s.className = 'h'; s.textContent = hear; words.appendChild(s); }
    else words.textContent = SENT.slice(0, n).join(' ');
  }
  function label(bold, rest) { state.innerHTML = ''; var b = document.createElement('b'); b.textContent = bold; state.appendChild(b);
    if (rest) { var s = document.createElement('span'); s.textContent = ' ' + rest; state.appendChild(s); } }
  function show(el) { [sky, dots, tick].forEach(function (x) { x.hidden = x !== el; }); }
  var heard = 0;
  function listen() {
    mode = 'listening'; t0 = Date.now(); heard = 0; rec.dataset.on = '1'; rec.setAttribute('aria-label', 'Stop');
    show(sky); label('listening', '0:00'); say(0);
    timer = setInterval(function () {
      var s = Math.floor((Date.now() - t0) / 1000);
      for (var c = 0; c < COLS; c++) {
        var want = 1 + Math.round(Math.random() * (ROWS - 1) * (0.35 + 0.65 * Math.sin((c + 1) / (COLS + 1) * Math.PI)));
        level[c] += Math.sign(want - level[c]) * Math.min(2, Math.abs(want - level[c]));
      }
      draw();
      var n = Math.min(SENT.length, Math.floor((Date.now() - t0) / 420));
      if (n !== heard) { heard = n; say(n); }
      label('listening', '0:' + (s < 10 ? '0' : '') + s);
    }, 130);
  }
  function write() {
    clearInterval(timer); mode = 'writing'; rec.disabled = true; rec.dataset.on = '';
    for (var c = 0; c < COLS; c++) level[c] = 0; draw();
    if (heard < 3) heard = SENT.length;
    show(dots); label('writing\\u2026'); say(heard);
    setTimeout(function () {
      mode = 'done'; show(tick); label('pasted'); say(heard);
      setTimeout(function () { mode = 'ready'; rec.disabled = false; rec.setAttribute('aria-label', 'Record');
        show(sky); label('ready', 'press the red block'); }, 1800);
    }, 1300);
  }
  rec.addEventListener('click', function () { if (mode === 'ready') listen(); else if (mode === 'listening') write(); });

  var shots = Array.prototype.slice.call(document.querySelectorAll('figure button'));
  var box = document.getElementById('box'), img = document.getElementById('box-img'), cap = document.getElementById('box-cap');
  var at = -1, last = null;
  function pick(i) { at = (i + shots.length) %% shots.length; var b = shots[at];
    img.src = b.dataset.full; img.alt = b.dataset.cap; cap.textContent = b.dataset.cap; }
  function open(i) { last = shots[i]; pick(i); box.hidden = false; document.getElementById('box-close').focus(); }
  function close() { box.hidden = true; img.removeAttribute('src'); if (last) last.focus(); }
  shots.forEach(function (b, i) { b.addEventListener('click', function () { open(i); }); });
  document.getElementById('box-prev').addEventListener('click', function () { pick(at - 1); });
  document.getElementById('box-next').addEventListener('click', function () { pick(at + 1); });
  document.getElementById('box-close').addEventListener('click', close);
  box.addEventListener('click', function (e) { if (e.target === box || e.target === img || e.target.classList.contains('stage')) close(); });
  document.addEventListener('keydown', function (e) {
    if (box.hidden) return;
    if (e.key === 'Escape') close();
    else if (e.key === 'ArrowLeft') pick(at - 1);
    else if (e.key === 'ArrowRight') pick(at + 1);
  });
})();
"""

TICK = ('<svg width="56" height="56" viewBox="0 0 56 56" aria-hidden="true"><rect width="56" height="56" rx="4" '
        'fill="var(--green)"/><path d="M14 29l10 10 19-21" fill="none" stroke="#FBFAF6" stroke-width="6" '
        'stroke-linecap="round" stroke-linejoin="round"/></svg>')
WARN = ('<svg width="58" height="52" viewBox="0 0 58 52" aria-hidden="true"><path d="M29 3L55 49H3Z" fill="var(--yellow)" '
        'stroke="var(--edge)" stroke-width="3" stroke-linejoin="round"/><path d="M29 19v15" stroke="var(--edge)" '
        'stroke-width="5" stroke-linecap="round"/><circle cx="29" cy="41.5" r="3" fill="var(--edge)"/></svg>')
BARS = "".join(f'<i class="s-bar" style="height:{h}px"></i>' for h in (16, 30, 46, 34, 22))
SIGNS = [
    ('<i class="s-rec"></i>' + BARS, "red", "your voice: record, stop, listening"),
    ('<i class="s-dot"></i><i class="s-dot"></i><i class="s-dot"></i>', "blue", "the app is working"),
    (TICK.replace('width="56" height="56"', 'width="48" height="48"'), "green", "done"),
    (WARN.replace('width="58" height="52"', 'width="54" height="48"'), "yellow", "the app needs you"),
    ('<i class="s-ink"></i>', "ink", "everything else"),
]


def build(made):
    e = html.escape
    groups = [(sec, [(n, c) for n, s, c, _ in S if s == sec and n in made]) for sec in SECTIONS]
    groups = [(sec, items) for sec, items in groups if items]
    parts = [
        "<title>Bauspiel</title>",
        '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">',
        '<meta name="claude:viewport-fit-sides" content="cover">',
        '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Jost:wght@400;700&display=swap">',
        f"<style>{CSS}</style>",
        '<div class="page">',
        '<header class="hero"><div>',
        '<p class="kicker">OpenRamble design system</p>',
        "<h1>Bauspiel</h1>",
        '<p class="motto">The signs you already know, as building blocks.</p>',
        "</div>",
        '<div class="play"><p class="words" id="words">&nbsp;</p>',
        '<div class="sky" id="sky"></div>',
        '<div class="dots" id="dots" hidden><i></i><i></i><i></i></div>',
        f'<div class="tick" id="tick" hidden>{TICK}</div>',
        '<button type="button" class="rec" id="rec" aria-label="Record"></button>',
        '<p class="state" id="state" aria-live="polite"><b>ready</b><span> press the red block</span></p>',
        "</div></header>",
        '<ul class="signs">',
    ]
    for glyph, name, meaning in SIGNS:
        parts.append(f'<li><div class="g">{glyph}</div><p><b>{name}</b>{e(meaning)}</p></li>')
    parts.append("</ul>")
    parts.append('<nav class="nav" aria-label="Sections">')
    for i, (sec, items) in enumerate(groups):
        parts.append(f'<a href="#s{i}">{e(sec.lower() if sec == "The system" else sec)}<span>{len(items)}</span></a>')
    parts.append("</nav>")
    for i, (sec, items) in enumerate(groups):
        parts.append(f'<section id="s{i}"><h2>{e(sec.lower() if sec == "The system" else sec)}</h2><div class="sheets">')
        for name, caption in items:
            src = made[name]
            cap = f"{sec} · {caption}"
            cls = ' class="wide"' if name in WIDE else ""
            parts.append(f'<figure{cls}><button type="button" data-full="{src}" data-cap="{e(cap)}" '
                         f'aria-label="Enlarge: {e(cap)}"><img src="{src}" alt="{e(cap)}" loading="lazy" '
                         f'width="1536" height="1024"></button><figcaption>{e(caption)}</figcaption></figure>')
        parts.append("</div></section>")
    parts.append("</div>")
    parts.append('<div class="box" id="box" hidden><div class="bar"><span id="box-cap"></span><div class="keys">'
                 '<button type="button" id="box-prev" aria-label="Previous sheet">←</button>'
                 '<button type="button" id="box-next" aria-label="Next sheet">→</button>'
                 '<button type="button" id="box-close" aria-label="Close">close</button></div></div>'
                 '<div class="stage"><img id="box-img" alt=""></div></div>')
    import json
    parts.append(f"<script>{JS % dict(sent=json.dumps(HERO))}</script>")
    # Character references, so the page reads the same whatever charset it is served with.
    page = "\n".join(parts).encode("ascii", "xmlcharrefreplace").decode()
    (SITE / "index.html").write_text(page)
    return groups


if __name__ == "__main__":
    made = convert()
    groups = build(made)
    print(len(made), "sheets ->", SITE / "index.html", [(s, len(i)) for s, i in groups])
