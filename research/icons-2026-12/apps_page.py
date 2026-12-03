"""The family in the real apps: one page of photographs taken from real builds. Writes out/apps.html.

Every picture is a capture of a running build (the Mac app through the local gallery, the iPhone app in the iOS
Simulator, the Windows and Linux page in headless Chrome). Nothing on this page is drawn for the page.
"""
import pathlib, shutil

HERE = pathlib.Path(__file__).parent
OUT = HERE / "out"
SHOTS = OUT / "apps"

PICTURES = [  # published name, source
    ("tools.png", "port/mac-tools.png"),
    ("mac-welcome.png", "port/mac/onboarding-welcome-dark.png"),
    ("mac-guide.png", "port/mac/guide-light.png"),
    ("mac-settings.png", "port/mac/settings-general-light.png"),
    ("mac-history.png", "port/mac/history-light.png"),
    ("iphone-home.png", "port/ios/home.png"),
    ("iphone-take-menu.png", "port/ios/take-menu.png"),
    ("iphone-settings.png", "port/ios/settings.png"),
    ("iphone-take.png", "port/ios/take.png"),
    ("desktop.png", "port/desktop-2x.png"),
]

CSS = """
:root{--page:#FBFAF6;--ink:#161616;--grey:#615F59;--soft:#E9E5DA;--red:#E03A26;
  --face:'Geologica',system-ui,sans-serif;--text:-apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,sans-serif}
@media (prefers-color-scheme:dark){:root{--page:#161616;--ink:#FBFAF6;--grey:#A5A29A;--soft:#302F2B;--red:#F0503A}}
html{background:var(--page)}
body{margin:0;padding:56px clamp(20px,5vw,72px) 96px;color:var(--ink);font:400 16px/24px var(--text);max-width:1180px;margin-inline:auto}
h1{font:800 clamp(34px,6vw,56px)/1.02 var(--face);font-variation-settings:'CRSV' 1;letter-spacing:-.01em;margin:0 0 10px;text-wrap:balance}
h2{font:800 20px/24px var(--face);font-variation-settings:'CRSV' 1;margin:72px 0 6px}
p{margin:0;color:var(--grey);max-width:60ch}
figure{margin:0}
img{display:block;max-width:100%;height:auto}
.sheet{margin-top:28px;border-radius:14px;overflow:hidden}
.row{display:grid;gap:16px;margin-top:20px;align-items:start}
.mac{grid-template-columns:1fr 1fr}
.phone{grid-template-columns:repeat(4,1fr)}
.phone img{border-radius:22px;box-shadow:0 0 0 1px var(--soft)}
.mac img{border-radius:12px}
.desk img{border-radius:10px}
@media (max-width:760px){.mac{grid-template-columns:1fr}.phone{grid-template-columns:1fr 1fr}}
"""

HTML = """<title>OpenRamble Icons in the Apps</title><meta name="claude:viewport-fit-sides" content="cover"><link rel="preconnect" href="https://fonts.googleapis.com"><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Geologica:wght,CRSV@700..800,1&display=swap"><style>{css}</style>
<h1>one family, in the real apps</h1>
<p>The disc and the redrawn block tools, photographed from running builds.</p>

<figure class="sheet"><img src="apps/tools.png" width="984" height="248" alt="All 30 tools at 24 and 16 pixels and the six signs, light and dark, drawn by the Mac build"></figure>

<h2>mac</h2>
<div class="row mac">
<img src="apps/mac-welcome.png" alt="The Mac welcome window, dark">
<img src="apps/mac-guide.png" alt="The Mac feature guide">
<img src="apps/mac-settings.png" alt="The Mac settings">
<img src="apps/mac-history.png" alt="The Mac history window">
</div>

<h2>iphone</h2>
<div class="row phone">
<img src="apps/iphone-home.png" alt="The iPhone home screen">
<img src="apps/iphone-take.png" alt="An iPhone take with its tools">
<img src="apps/iphone-take-menu.png" alt="The menu of an iPhone take">
<img src="apps/iphone-settings.png" alt="The iPhone settings">
</div>

<h2>windows, linux</h2>
<div class="row desk"><img src="apps/desktop.png" alt="The Windows and Linux first page"></div>
"""


def main():
    SHOTS.mkdir(parents=True, exist_ok=True)
    for name, source in PICTURES:
        shutil.copyfile(HERE / source, SHOTS / name)
    (OUT / "apps.html").write_text(HTML.replace("{css}", CSS))
    print("wrote", OUT / "apps.html", "and", len(PICTURES), "pictures")


if __name__ == "__main__":
    main()
