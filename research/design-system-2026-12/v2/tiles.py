#!/usr/bin/env python3
"""Photographs every part of the page for review: light and dark at 1300 wide, light at 390 wide (phone),
crops the blank tail and cuts each into tiles a reader can view at full size. Output: shots/crit/<part>-<look>-<n>.png"""
import subprocess, pathlib, sys
from concurrent.futures import ThreadPoolExecutor
from PIL import Image, ImageChops
here = pathlib.Path(__file__).parent; out = here / "shots" / "crit"; out.mkdir(parents=True, exist_ok=True)
parts = {"00": "hero", "10": "scenes", "20": "icons", "30": "controls", "40": "type", "50": "colour", "55": "shape", "60": "motion", "70": "marks"}
looks = {"light": ("light", 1300, 1), "dark": ("dark", 1300, 1), "phone": ("light", 390, 2), "phonedark": ("dark", 390, 2)}
def one(job):
    pre, name, look = job; theme, w, sc = looks[look]
    h = 9000 if w > 500 else 8000
    raw = out / f"_{name}-{look}.png"
    subprocess.run([str(here / "shot.sh"), f"dist/p{pre}.html?theme={theme}", str(raw), str(w), str(h), str(sc)], cwd=here, check=False)
    if not raw.exists(): return f"{name}-{look}: no shot"
    im = Image.open(raw).convert("RGB"); bg = Image.new("RGB", im.size, im.getpixel((2, im.height - 2)))
    box = ImageChops.difference(im, bg).getbbox(); bottom = min(im.height, (box[3] if box else im.height) + 40 * sc)
    im = im.crop((0, 0, im.width, bottom)); th = 1500 * (1 if w > 500 else sc); n = 0; y = 0
    while y < im.height:
        n += 1; im.crop((0, y, im.width, min(im.height, y + th))).save(out / f"{name}-{look}-{n:02d}.png"); y += th - 60
    raw.unlink(); return f"{name}-{look}: {im.height // sc} px, {n} tiles" + (" (reached the shot height, tail may be cut)" if bottom >= h * sc - 2 else "")
jobs = [(p, n, l) for p, n in parts.items() for l in (sys.argv[1:] or ["light", "dark", "phone"])]
with ThreadPoolExecutor(6) as ex:
    for r in ex.map(one, jobs): print(r)
