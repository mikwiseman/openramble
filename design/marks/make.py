#!/usr/bin/env python3
"""Paper app artwork, menu bar templates and system tray images.

The Apple projects consume Paper.icon directly. Run on a Mac with Xcode,
Pillow and rsvg-convert to refresh the other clients from the same artwork.
"""
from io import BytesIO
import json
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

from PIL import Image

HERE = Path(__file__).resolve().parent
APPS = HERE.parents[1] / "apps"
DOCUMENT = HERE.parent / "Paper.icon"
PALETTE = json.loads((HERE.parent / "tokens.json").read_text())["colour"]
MAC = APPS / "macos/OpenRamble/Assets.xcassets/Marks"
DESKTOP = APPS / "desktop/src-tauri/icons"
ANDROID = APPS / "android/app/src/main/res"


def render(document, width):
    png = subprocess.check_output(["rsvg-convert", "-w", str(width)], input=document.encode())
    return Image.open(BytesIO(png)).convert("RGBA")


def menu_and_tray():
    for state in ("ready", "listening", "writing", "needs"):
        svg = (HERE / f"states/mark-{state}.svg").read_text()
        role = PALETTE["live" if state == "listening" else "ink"]
        for scale in (1, 2):
            def menu(name, suffix, ink):
                image = Image.new("RGBA", (18 * scale, 16 * scale))
                image.alpha_composite(render(svg.replace("currentColor", ink), 16 * scale), (scale, 0))
                image.save(MAC / f"{name}.imageset/{name}{suffix}@{scale}x.png")

            menu("menubar-" + state, "", "#000000")
            if state != "ready":
                for look, suffix in (("light", ""), ("dark", "-dark")):
                    menu(f"menubar-{state}-colour", suffix, role[look])
        for look in ("light", "dark"):
            for px in (16, 20, 24, 32):
                render(svg.replace("currentColor", role[look]), px).save(DESKTOP / f"tray/{state}-{px}-{look}.png")


def vector(path, width, body):
    path.write_text(
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        f'    android:width="{width}dp" android:height="{width}dp"\n'
        f'    android:viewportWidth="{width}" android:viewportHeight="{width}">\n'
        f'    {body}\n</vector>\n'
    )


def android():
    drawable = ANDROID / "drawable"
    bar, glass = (ET.parse(DOCUMENT / f"Assets/{name}.svg").getroot()[0].attrib["d"]
                  for name in ("bar", "glass"))
    # Fit the 1024 canvas to 80dp, centered in the adaptive mask's safe zone.
    for variant, ink, outer in (("foreground", "#FBFAF8", "#D8D6D4"), ("monochrome", "#000000", "#B2000000")):
        vector(drawable / f"ic_launcher_{variant}.xml", 108,
               '<group android:translateX="14" android:translateY="14" '
               'android:scaleX="0.078125" android:scaleY="0.078125">\n'
               f'        <path android:pathData="{bar}" android:fillColor="{ink}"/>\n'
               f'        <path android:pathData="{glass}" android:fillColor="{outer}"/>\n'
               '    </group>')
    (ANDROID / "values/ic_launcher_background.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
        '    <color name="ic_launcher_background">#FF1B1916</color>\n</resources>\n')
    paths = ET.parse(HERE / "states/mark-ready.svg").getroot()
    strokes = "\n".join(f'        <path android:pathData="{p.attrib["d"]}" android:fillColor="#FFFFFFFF"/>'
                        for p in paths)
    vector(drawable / "ic_stat_openramble.xml", 24,
           '<group android:translateX="4" android:translateY="4">\n' + strokes + "\n    </group>")


def export_icons():
    xcode = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip()).parent
    tool = xcode / "Applications/Icon Composer.app/Contents/Executables/ictool"
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "app.png"
        subprocess.run([tool, DOCUMENT, "--export-image", "--output-file", path,
                        "--platform", "iOS", "--rendition", "Default",
                        "--width", "1024", "--height", "1024", "--scale", "1"], check=True)
        tile = Image.open(path).convert("RGBA")

    def scaled(px):
        return tile.resize((px, px), Image.Resampling.LANCZOS)

    scaled(512).save(DESKTOP / "icon.png")
    scaled(32).save(DESKTOP / "tray.png")
    scaled(256).save(DESKTOP / "icon.ico", sizes=[(px, px) for px in (16, 20, 24, 32, 40, 48, 64, 128, 256)])
    # Extend the interior gradient to the edges of the square Play artwork.
    # This removes the iOS rim while preserving the original lighting on the glass.
    margin = tile.width // 5
    inner = tile.crop((margin, margin, tile.width - margin, tile.height - margin)).convert("RGB")
    square = Image.new("RGB", tile.size)
    for y in range(tile.height):
        row = min(max(y - margin, 0), inner.height - 1)
        square.paste(inner.getpixel((0, row)), (0, y, tile.width, y + 1))
    square.paste(inner, (margin, margin))
    square.resize((512, 512), Image.Resampling.LANCZOS).save(APPS / "android/store/play-icon-512.png")
    for density, px in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
        for name in ("ic_launcher", "ic_launcher_round"):
            scaled(px).save(ANDROID / f"mipmap-{density}/{name}.png")


if __name__ == "__main__":
    menu_and_tray()
    android()
    export_icons()
