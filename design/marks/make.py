#!/usr/bin/env python3
"""Reed app artwork, menu bar images and system tray images.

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
        drawing = "recording" if state == "listening" else state
        path = HERE / f"states/mark-{drawing}.svg"
        if state == "needs":
            path = HERE.parent / "icons/signs/alert.svg"
        svg = path.read_text()

        def artwork(look):
            return svg.replace("currentColor", PALETTE["ink"][look]).replace(
                'fill="red"', f'fill="{PALETTE["live"][look]}"')

        for scale in (1, 2):
            def menu(name, suffix, source):
                image = Image.new("RGBA", (18 * scale, 16 * scale))
                image.alpha_composite(render(source, 16 * scale), (scale, 0))
                image.save(MAC / f"{name}.imageset/{name}{suffix}@{scale}x.png")

            if state != "listening":
                menu("menubar-" + state, "", svg.replace("currentColor", "#000000"))
            if state != "ready":
                name = "menubar-listening" if state == "listening" else f"menubar-{state}-colour"
                for look, suffix in (("light", ""), ("dark", "-dark")):
                    menu(name, suffix, artwork(look))
        for look in ("light", "dark"):
            for px in (16, 20, 24, 32):
                render(artwork(look), px).save(DESKTOP / f"tray/{state}-{px}-{look}.png")


def vector(path, width, body):
    path.write_text(
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        f'    android:width="{width}dp" android:height="{width}dp"\n'
        f'    android:viewportWidth="{width}" android:viewportHeight="{width}">\n'
        f'    {body}\n</vector>\n'
    )


def launcher_layers():
    return [ET.parse(DOCUMENT / f"Assets/{name}.svg").getroot()[0].attrib
            for name in ("reed", "dot")]


def android():
    drawable = ANDROID / "drawable"
    # Center the 72dp visible canvas. Both shapes fit inside the 66dp safe circle.
    for variant in ("foreground", "monochrome"):
        shapes = []
        for layer in launcher_layers():
            color = layer["fill"] if variant == "foreground" else "#000000"
            shapes.append(f'        <path android:pathData="{layer["d"]}" android:fillColor="{color}"/>')
        vector(drawable / f"ic_launcher_{variant}.xml", 108,
               '<group android:translateX="18" android:translateY="18" '
               'android:scaleX="0.0703125" android:scaleY="0.0703125">\n'
               + "\n".join(shapes) + '\n    </group>')
    (ANDROID / "values/ic_launcher_background.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
        '    <color name="ic_launcher_background">#FFCD29</color>\n</resources>\n')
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
    # Play masks a full square. The plugin supplies its own rounded contour.
    background = json.loads((DOCUMENT / "icon.json").read_text())["fill-specializations"][0]["value"]
    top, bottom = [srgb_hex(stop) for stop in background["linear-gradient"]]
    paths = "\n".join(f'  <path d="{layer["d"]}" fill="{layer["fill"]}"/>' for layer in launcher_layers())

    def logo(radius):
        return f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="gold" x2="0" y2="1">
      <stop stop-color="{top}"/>
      <stop offset="1" stop-color="{bottom}"/>
    </linearGradient>
  </defs>
  <rect width="1024" height="1024" rx="{radius}" fill="url(#gold)"/>
{paths}
</svg>
'''

    (APPS.parent / "plugins/openramble/assets/logo.svg").write_text(logo(232))
    render(logo(0), 512).convert("RGB").save(APPS / "android/store/play-icon-512.png")
    circle = render(logo(512), 1024)
    for density, px in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
        folder = ANDROID / f"mipmap-{density}"
        scaled(px).save(folder / "ic_launcher.png")
        circle.resize((px, px), Image.Resampling.LANCZOS).save(folder / "ic_launcher_round.png")


def srgb_hex(stop):
    channels = stop.removeprefix("srgb:").split(",")[:3]
    return "#" + "".join(f"{round(float(channel) * 255):02X}" for channel in channels)


if __name__ == "__main__":
    menu_and_tray()
    android()
    export_icons()
