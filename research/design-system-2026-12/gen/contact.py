#!/usr/bin/env python3
"""Contact sheets for checking: one image per direction, six sheets in a 3×2 grid."""
import sys
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
NAMES = ["1-foundations", "2-components", "3-iphone", "4-mac-desktop", "5-mac-windows", "6-icons"]
W, H, GAP = 760, 507, 8
for slug in sys.argv[1:]:
    sheet = Image.new("RGB", (3 * W + 4 * GAP, 2 * H + 3 * GAP), "#7A7A7A")
    for i, n in enumerate(NAMES):
        p = ROOT / "out" / slug / f"{n}.png"
        if p.exists():
            im = Image.open(p).convert("RGB").resize((W, H), Image.LANCZOS)
            sheet.paste(im, (GAP + (i % 3) * (W + GAP), GAP + (i // 3) * (H + GAP)))
    out = ROOT / "review" / "contact" / f"{slug}.jpg"
    sheet.save(out, quality=90)
    print(out)
