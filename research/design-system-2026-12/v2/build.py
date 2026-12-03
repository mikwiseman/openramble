#!/usr/bin/env python3
"""Builds dist/index.html: one page in the artifact shape (no doctype/html/head/body). system.css, page.css and css/*.css are
inlined, parts/*.html follow in name order, then page.js and js/*.js.
`python3 build.py 30` also writes dist/p30.html holding only the parts whose file name starts with 30 (for a part's own screenshots)."""
import pathlib, shutil, sys
here = pathlib.Path(__file__).parent
dist = here / "dist"; dist.mkdir(exist_ok=True)
css = "\n".join(p.read_text() for p in [here / "system.css", here / "page.css", *sorted((here / "css").glob("*.css"))])
js = "\n".join(p.read_text() for p in [here / "page.js", *sorted((here / "js").glob("*.js"))] if p.exists())
head = """<meta charset="utf-8">
<title>Bauspiel</title>
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="claude:viewport-fit-sides" content="cover">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Geologica:CRSV,wght@0..1,100..900&display=swap">
"""
def page(prefix=""):
    parts = "\n".join(p.read_text() for p in sorted((here / "parts").glob("*.html")) if p.name.startswith(prefix))
    return f"{head}<style>\n{css}\n</style>\n<div class=\"page\">\n{parts}\n</div>\n<script>\n{js}\n</script>\n"
(dist / "index.html").write_text(page())
for prefix in sys.argv[1:]:
    (dist / f"p{prefix}.html").write_text(page(prefix))
src = here.parent / "site-bauspiel" / "img"
if src.exists():
    (dist / "img").mkdir(exist_ok=True)
    for f in src.glob("*.jpg"):
        if not (dist / "img" / f.name).exists(): shutil.copy(f, dist / "img" / f.name)
print("built", (dist / "index.html").stat().st_size, "bytes")
