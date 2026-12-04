#!/usr/bin/env python3
"""Generates the 1024x500 Google Play feature graphic in OpenRamble's Bauspiel style (4x supersampled)."""
import json
import pathlib
from PIL import Image, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent.parent
STORE = pathlib.Path(__file__).resolve().parent
TOKENS = json.loads((ROOT / "design/tokens.json").read_text())["colour"]

PAGE = TOKENS["page"]["light"]
INK = TOKENS["ink"]["light"]
GREY = TOKENS["grey"]["light"]
SOFT = TOKENS["soft"]["light"]
RED = TOKENS["red"]["light"]
BLUE = TOKENS["blue"]["light"]
GREEN = TOKENS["green"]["light"]

S = 4
W, H = 1024 * S, 500 * S
img = Image.new("RGB", (W, H), PAGE)
draw = ImageDraw.Draw(img)

icon = Image.open(STORE / "play-icon-512.png").convert("RGBA")
mark_size = 360 * S
icon_resized = icon.resize((mark_size, mark_size), Image.Resampling.LANCZOS)
img.paste(icon_resized, (W - mark_size - 56 * S, (H - mark_size) // 2), icon_resized)

font_bold = ImageFont.truetype(str(ROOT / "design/fonts/GeologicaBauspiel-Bold.ttf"), 74 * S)
font_sub_bold = ImageFont.truetype(str(ROOT / "design/fonts/GeologicaBauspiel-Bold.ttf"), 36 * S)
font_sub = ImageFont.truetype(str(ROOT / "design/fonts/GeologicaBauspiel-Light.ttf"), 27 * S)
font_badge = ImageFont.truetype(str(ROOT / "design/fonts/GeologicaBauspiel-Bold.ttf"), 17 * S)

x0 = 76 * S
draw.text((x0, 108 * S), "OpenRamble", fill=INK, font=font_bold)
draw.text((x0, 206 * S), "say anything.", fill=INK, font=font_sub_bold)
draw.text((x0, 268 * S), "Private, 100% on-device voice dictation\nand offline keyboard for Android.", fill=GREY, font=font_sub)

pills = [
    (RED, "offline voice"),
    (BLUE, "on-device engine"),
    (GREEN, "zero cloud"),
]
px = x0
py = 376 * S
for color, label in pills:
    bbox = draw.textbbox((0, 0), label, font=font_badge)
    tw = bbox[2] - bbox[0]
    pw = tw + 40 * S
    ph = 36 * S
    draw.rounded_rectangle([px, py, px + pw, py + ph], radius=4 * S, fill=SOFT)
    r = 6 * S
    cx = px + 18 * S
    cy = py + ph // 2
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=color)
    draw.text((px + 30 * S, py + 7 * S), label, fill=INK, font=font_badge)
    px += pw + 12 * S

out_path = STORE / "feature-graphic-1024x500.png"
img.resize((1024, 500), Image.Resampling.LANCZOS).save(out_path, format="PNG")
print(f"wrote {out_path}")
