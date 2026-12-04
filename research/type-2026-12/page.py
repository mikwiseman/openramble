#!/usr/bin/env python3
"""One family: photographs of the iPhone app as it is today beside the same screens from the trial build, which sets
the labels, the sentences and the person's words in one family, Geologica.

    app/state.sh en|ru [APP]   puts the sample takes into the simulator and starts the app (with APP, installs it first)
    app/shoot.sh NAME          photographs the screen in the light and the dark look, into app/shots/
    python3 page.py            writes out/faces.html (the page as published), out/faces-local.html (the same with a
                               doctype, for a photograph in headless Chrome; "?theme=dark", "?show=one") and out/shots/

"today" is 0.51.0; "one" is the build of pull request 136, which is now on main. Both ran in the same simulator with
the same takes; state.sh and shoot.sh name that simulator by its identifier, so put your own there. A wide window shows the two side by side; a narrow one shows one screen at the iPhone's own size and a
switch that changes the build in place."""
import pathlib
from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE / "out"; (OUT / "shots").mkdir(parents=True, exist_ok=True)
W, H = 1206, 2622
CUT = 1206          # a take, opened: the top of the screen, where the words are

# heading, screen, language, cut
PAIRS = [("", "home", "en", False), ("a take, opened", "take", "en", True), ("settings", "settings", "en", False),
         ("по-русски", "home", "ru", False), ("", "take", "ru", True)]
ALT = {"home": "The list of takes", "take": "One take, opened", "settings": "Settings"}

for _, screen, lang, cut in PAIRS:
    for build in ("today", "one"):
        for look in ("light", "dark"):
            name = f"{build}-{screen}-{lang}-{look}.png"
            im = Image.open(HERE / "app" / "shots" / name).convert("RGB")
            assert im.size == (W, H), (name, im.size)
            im.paste(im.getpixel((8, 8)), (0, 0, 4, 4))     # the simulator leaves a black mark in the corner
            (im.crop((0, 0, W, CUT)) if cut else im).save(OUT / "shots" / name, optimize=True)

def fig(build, name, screen, lang, cut):
    h = CUT if cut else H
    imgs = "".join(
        f'<img class="{look}" src="shots/{build}-{screen}-{lang}-{look}.png" width="{W}" height="{h}" loading="lazy" '
        f'alt="{ALT[screen]}, {name}, {look}">' for look in ("light", "dark"))
    return f'<figure class="{build}"><div class="phone{" cut" if cut else ""}">{imgs}</div><figcaption>{name}</figcaption></figure>'

def pair(heading, screen, lang, cut):
    h2 = f"<h2>{heading}</h2>" if heading else ""
    return f'{h2}<div class="pair">{fig("today", "today", screen, lang, cut)}{fig("one", "one family", screen, lang, cut)}</div>'

CSS = """
/* the page is set the way it proposes: labels in Geologica Bold, lowercase; sentences in Geologica Light */
:root {
  --page: #FBFAF6; --ink: #161616; --grey: #615F59; --raised: #FFFFFF; --edge: #D9D4C7; --on-ink: #FBFAF6;
  --light: block; --dark: none;
  --face: 'Geologica', 'Avenir Next', 'Segoe UI', system-ui, sans-serif;
}
@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) {
  --page: #161616; --ink: #FBFAF6; --grey: #A5A29A; --raised: #2A2926; --edge: #3B3A36; --on-ink: #161616;
  --light: none; --dark: block; color-scheme: dark } }
:root[data-theme="dark"] {
  --page: #161616; --ink: #FBFAF6; --grey: #A5A29A; --raised: #2A2926; --edge: #3B3A36; --on-ink: #161616;
  --light: none; --dark: block; color-scheme: dark }
body { background: var(--page); color: var(--ink); font: 300 17px/26px var(--face); font-variation-settings: 'CRSV' 1;
  padding-block: 56px 120px; padding-left: max(20px, env(safe-area-inset-left, 0px)); padding-right: max(20px, env(safe-area-inset-right, 0px)); }
.wrap { max-width: 836px; margin-inline: auto; }
h1 { font-weight: 800; font-size: clamp(40px, 9vw, 64px); line-height: 1; letter-spacing: -.02em; margin: 0 0 14px; }
h2 { font-weight: 700; font-size: 20px; line-height: 24px; margin: 72px 0 0; }
.lede { margin: 0; color: var(--grey); max-width: 44ch; text-wrap: balance; }
.pair { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 32px; margin-top: 24px; }
.pair + .pair { margin-top: 40px; }
figure { margin: 0; min-width: 0; display: flex; flex-direction: column; gap: 12px; }
figcaption { font-weight: 700; font-size: 15px; line-height: 20px; padding-inline: 4px; }
.phone { overflow: hidden; border-radius: 13.7% / 6.3%; box-shadow: 0 0 0 1px var(--edge); background: var(--page); }
.phone.cut { border-radius: 13.7% 13.7% 0 0 / 13.7% 13.7% 0 0; box-shadow: none; border: 1px solid var(--edge); border-bottom: 0;
  -webkit-mask-image: linear-gradient(#000 70%, transparent); mask-image: linear-gradient(#000 70%, transparent); }
.phone img { width: 100%; height: auto; }
.phone img.light { display: var(--light); }
.phone img.dark { display: var(--dark); }
.flip { display: none; }

/* a narrow window: one screen at the iPhone's own size, and a switch that changes the build in place */
@media (max-width: 720px) {
  .pair { grid-template-columns: minmax(0, 1fr); gap: 28px; }
  .js .pair { margin-inline: calc(-1 * max(20px, env(safe-area-inset-left, 0px))) calc(-1 * max(20px, env(safe-area-inset-right, 0px))); }
  .js .pair > figure { grid-area: 1 / 1; }
  .js .pair figcaption { display: none; }
  .js .phone, .js .phone.cut { border-radius: 0; box-shadow: none; border: 0; border-block: 1px solid var(--edge); }
  .js .phone.cut { border-bottom: 0; }
  .js .pair > .one, .js.show-one .pair > .today { visibility: hidden; }
  .js.show-one .pair > .one { visibility: visible; }
  .js .flip { display: flex; position: fixed; z-index: 5; left: 50%; transform: translateX(-50%);
    bottom: calc(18px + env(safe-area-inset-bottom, 0px)); padding: 4px; gap: 2px; border-radius: 999px;
    background: var(--raised); box-shadow: 0 0 0 1px var(--edge), 0 8px 28px rgb(0 0 0 / .16); }
}
.flip button { font: 700 15px/20px var(--face); font-variation-settings: 'CRSV' 1; color: var(--ink); background: none; border: 0;
  padding: 10px 18px; border-radius: 999px; white-space: nowrap; cursor: pointer; }
.flip button[aria-pressed="true"] { background: var(--ink); color: var(--on-ink); }
.end { margin: 72px 0 0; color: var(--grey); font-size: 15px; line-height: 22px; max-width: 52ch; }
"""

JS = """
const root = document.documentElement, buttons = document.querySelectorAll('.flip button');
const show = one => { root.classList.toggle('show-one', one); buttons.forEach(b => b.setAttribute('aria-pressed', (b.dataset.v === 'one') === one)); };
root.classList.add('js');
buttons.forEach(b => b.addEventListener('click', () => show(b.dataset.v === 'one')));
document.querySelectorAll('.pair').forEach(p => p.addEventListener('click', () => {
  if (matchMedia('(max-width: 720px)').matches) show(!root.classList.contains('show-one')); }));
"""

HEAD = ('<title>OpenRamble One Family</title><meta name="claude:viewport-fit-sides" content="cover">'
        '<link rel="preconnect" href="https://fonts.googleapis.com">'
        '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Geologica:CRSV,wght@0..1,100..900&display=swap">')

BODY = f"""<div class="wrap">
<h1>one family</h1>
<p class="lede">Today the iPhone speaks in two faces. Here are the same screens in one.</p>
{"".join(pair(*p) for p in PAIRS)}
<p class="end">Photographs of the app itself: 0.51.0, and a trial build with the same takes.</p>
</div>
<div class="flip" role="group" aria-label="Which build"><button type="button" data-v="today" aria-pressed="true">today</button><button type="button" data-v="one" aria-pressed="false">one family</button></div>"""

page = f"{HEAD}<style>{CSS}</style>\n{BODY}\n<script>{JS}</script>\n"
(OUT / "faces.html").write_text(page)
(OUT / "faces-local.html").write_text(
    '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">'
    "<style>body{margin:0}img{max-width:100%}</style><script>document.documentElement.dataset.theme = new URLSearchParams(location.search).get('theme') || 'light'</script>" + page
    + "<script>if (new URLSearchParams(location.search).get('show') === 'one') document.querySelector('.flip [data-v=one]').click()</script>")
print("wrote", (OUT / "faces.html").stat().st_size, "bytes and", sum(f.stat().st_size for f in (OUT / "shots").iterdir()) // 1024, "KB of photographs")
