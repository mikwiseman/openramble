#!/usr/bin/env python3
"""The pictures for the OpenRamble 0.52 post: one situation a picture, drawn in Bauspiel blocks.

    python3 make.py          # writes <name>-ru.svg/.png and <name>-en.svg/.png beside this file

Each picture is the same model before our training on the left and after it on the right, as two
fields of a hundred marks, with the number under each field. The marks keep the app's meanings
(design/tokens.json): a red disc is your voice arriving whole, an ink block is somebody else's
words, a yellow block is a word that needs you, a blue block is the app working. Type is Geologica
Bauspiel from fonts/ beside this file, cut down to the letters used and carried inside each SVG, so an SVG is
one file. A PNG is the same SVG photographed by headless Chrome at twice the size, for Telegram.

Where each number comes from is written beside it in CARDS. Change a number only there.
"""
from __future__ import annotations

import base64
import io
import subprocess
import sys
import tempfile
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[3]
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

W, H, M = 1280, 1600, 80
COLS = (M, W // 2 + 40)                 # where the two big fields start
BIG = W // 2 - M - 40                   # and how wide each is: 520
PAGE, INK, GREY, SOFT = "#FBFAF6", "#161616", "#615F59", "#E9E5DA"
RED, BLUE, YELLOW = "#E03A26", "#2456C8", "#F4C21C"
WEIGHTS = {300: "Light", 700: "Bold", 800: "ExtraBold"}
MARK = ('<path d="M492 802.24V221.76A12 12 0 0 0 478.68 209.83A304 304 0 0 0 478.68 814.17A12 12 0 0 0 492 802.24Z" '
        'fill="#E03A26"/><path d="M532 221.76A12 12 0 0 1 545.32 209.83A304 304 0 0 1 778.78 366.25A12 12 0 0 1 '
        '768.25 384H544A12 12 0 0 1 532 372ZM532 436A12 12 0 0 1 544 424H793.94A12 12 0 0 1 805.52 432.88A304 304 '
        '0 0 1 805.52 591.12A12 12 0 0 1 793.94 600H544A12 12 0 0 1 532 588ZM532 652A12 12 0 0 1 544 640H768.25A12 '
        '12 0 0 1 778.78 657.75A304 304 0 0 1 545.32 814.17A12 12 0 0 1 532 802.24Z" fill="#161616"/>')

# Every number, with its source.
#   OpenRamble Voice v3 is the shipped 4-bit file on the 0.52.0 engine build: gate run
#     "confirm-v3-0.52.0-ore" (every suite reports runtime "ore 0.1.0"), scored by boards/gate_report.py
#     against the run "shipped", which is Parakeet Ultra as OpenRamble shipped it in 0.45.0.
#   cafe: "Crowd, a voice after you, 15 dB under: bad takes", 100 clips a language. A bad take has more
#     than a quarter of its words wrong. Russian 93% -> 3%, English 78% -> 3%. Others from the same table:
#     FluidVoice Pro 9% and 9%, Whisper Large v3 Turbo 25% and 14%, Apple 76% (English only).
#     Not drawn, and inside the margin of our 3%: FluidVoice Mini 4% (English), TheStage Whisper 6% and 6%.
#   silence: "Crowd, you say nothing, four far voices: words a minute". Russian 67.8 -> 3.0, English
#     53.5 -> 1.0. Others: Whisper 27.9 and 33.6, FluidVoice Pro 48.9 and 30.5, Apple 22.6 (English only).
#   two languages: "An hour of Russian and English in turn, as a file: word errors", 13.20% -> 5.90%.
#   engine: research/own-engine-2026-11/LEDGER.md, "Measured results (Apple M4 Pro, Parakeet Ultra Q4_K_M)",
#     30 s clip, median of 20 runs on an idle Mac: 271.0 against 133.1 ms, peak 298.6 against 60.0 MB.
#     engine/src and engine/include hold 9,961 lines.
BEFORE = {"ru": ("Parakeet Ultra", "наша модель до обучения"), "en": ("Parakeet Ultra", "our model before training")}
AFTER = {"ru": ("OpenRamble Voice v3", "она же после обучения"), "en": ("OpenRamble Voice v3", "the same model, trained")}
FLUID, WHISPER, APPLE = ("FluidVoice Pro", ""), ("Whisper", "Large v3 Turbo"), ("Apple", "SpeechTranscriber")
CARDS = [
    {
        "file": "openramble-0.52-1-cafe", "field": "takes",
        "tag": {"ru": "voice v3", "en": "voice v3"},
        "ru": {"title": ["ты договорил.", "рядом ещё говорят."],
               "before": (93, ["дубля из ста", "испорчено"]), "after": (3, ["дубля из ста", "испорчено"]),
               "others": [(9, FLUID), (25, WHISPER)],
               "foot": "испорчен — больше четверти слов неверны · 100 русских записей"},
        "en": {"title": ["you finish.", "someone keeps talking."],
               "before": (78, ["takes in a hundred", "spoiled"]), "after": (3, ["takes in a hundred", "spoiled"]),
               "others": [(9, FLUID), (14, WHISPER), (76, APPLE)],
               "foot": "spoiled: over a quarter of the words wrong · 100 English clips"},
    },
    {
        "file": "openramble-0.52-2-silence", "field": "words",
        "tag": {"ru": "voice v3", "en": "voice v3"},
        "ru": {"title": ["ты молчишь.", "рядом говорят четверо."],
               "before": (68, ["чужих слов", "в минуту"]), "after": (3, ["чужих слова", "в минуту"]),
               "others": [(28, WHISPER), (49, FLUID)],
               "foot": "один блок — одно слово, которого ты не говорил · 100 русских записей"},
        "en": {"title": ["you say nothing.", "four people talk nearby."],
               "before": (53, ["of their words", "a minute"]), "after": (1, ["of their words", "a minute"]),
               "others": [(23, APPLE), (30, FLUID), (34, WHISPER)],
               "foot": "one block is one word you never said · 100 English clips"},
    },
    {
        "file": "openramble-0.52-3-two-languages", "field": "fix",
        "tag": {"ru": "voice v3", "en": "voice v3"},
        "ru": {"title": ["то по-русски,", "then in English."],
               "before": (13, ["слов из ста", "править"]), "after": (6, ["слов из ста", "править"]),
               "turns": "час записи, языки по очереди",
               "foot": "13,2% и 5,9% ошибок в словах"},
        "en": {"title": ["now in English,", "потом по-русски."],
               "before": (13, ["words in a hundred", "to fix"]), "after": (6, ["words in a hundred", "to fix"]),
               "turns": "an hour of speech, the two languages in turn",
               "foot": "13.2% and 5.9% word errors"},
    },
    {
        "file": "openramble-0.52-4-engine", "field": "engine",
        "tag": {"ru": "движок ore", "en": "the ore engine"},
        "ru": {"title": ["свой движок.", "вдвое быстрее."],
               "before": ("transcribe.cpp", "чужой, был раньше"), "after": ("ore", "свой"),
               "rows": [("30 секунд речи на M4 Pro", "блок — 10 мс", BLUE, (27, "271", "мс"), (13, "133", "мс")),
                        ("память на пике", "блок — 10 МБ", INK, (30, "299", "МБ"), (6, "60", "МБ"))],
               "foot": "около 10 000 строк на C и Metal · без сторонних библиотек · MIT"},
        "en": {"title": ["our own engine.", "twice as fast."],
               "before": ("transcribe.cpp", "borrowed, what we used"), "after": ("ore", "our own"),
               "rows": [("30 seconds of speech on an M4 Pro", "a block is 10 ms", BLUE, (27, "271", "ms"), (13, "133", "ms")),
                        ("peak memory", "a block is 10 MB", INK, (30, "299", "MB"), (6, "60", "MB"))],
               "foot": "about 10,000 lines of C and Metal · no outside libraries · MIT"},
    },
]
OTHERS = {"ru": "у других", "en": "the others"}


def font_bytes(style: str) -> bytes:
    name = f"research/voice-2026-11/publish/cards/fonts/GeologicaBauspiel-{style}.ttf"
    local = REPO / name
    if local.exists():
        return local.read_bytes()
    return subprocess.run(["git", "-C", str(REPO), "show", f"origin/main:{name}"], check=True, capture_output=True).stdout


class Type:
    """The three weights: measures a line, remembers the letters it was asked for, embeds only those."""

    raw = {}

    def __init__(self) -> None:
        if not Type.raw:
            Type.raw = {w: font_bytes(s) for w, s in WEIGHTS.items()}
        self.fonts = {w: TTFont(io.BytesIO(b)) for w, b in Type.raw.items()}
        self.used = {w: set() for w in WEIGHTS}

    def width(self, text: str, size: float, weight: int) -> float:
        font = self.fonts[weight]
        cmap, hmtx, upm = font.getBestCmap(), font["hmtx"], font["head"].unitsPerEm
        missing = [c for c in text if ord(c) not in cmap]
        if missing:
            raise SystemExit(f"Geologica Bauspiel {WEIGHTS[weight]} has no glyph for {missing!r}")
        self.used[weight].update(text)
        return sum(hmtx[cmap[ord(c)]][0] for c in text) * size / upm + track(size, weight) * size * len(text)

    def lead(self, text: str, size: float, weight: int) -> float:
        """The white a letter carries on its left, which large type must give back to sit on the margin."""
        font = self.fonts[weight]
        glyph = font["glyf"][font.getBestCmap()[ord(text[0])]]
        return getattr(glyph, "xMin", 0) * size / font["head"].unitsPerEm

    def cap(self, size: float) -> float:
        """How tall a numeral or a capital stands."""
        font = self.fonts[800]
        return font["OS/2"].sCapHeight * size / font["head"].unitsPerEm

    def css(self) -> str:
        faces = []
        for weight, letters in self.used.items():
            if not letters:
                continue
            font = TTFont(io.BytesIO(Type.raw[weight]))
            cutter = subset.Subsetter(subset.Options(notdef_outline=True))
            cutter.populate(text="".join(sorted(letters)))
            cutter.subset(font)
            out = io.BytesIO()
            font.save(out)
            data = base64.b64encode(out.getvalue()).decode()
            faces.append(f"@font-face{{font-family:GB;font-weight:{weight};src:url(data:font/ttf;base64,{data})}}")
        return "".join(faces) + "text{font-family:GB,sans-serif}"


def track(size: float, weight: int) -> float:
    """The label face is set 2% tighter from 28 up (design/tokens.json)."""
    return -0.02 if weight >= 700 and size >= 28 else 0.0


def esc(text: str) -> str:
    return text.replace("&", "&amp;").replace("<", "&lt;")


def radius(side: float) -> float:
    return 1.5 if side <= 12 else 3 if side <= 56 else 6


def field(what: str, x: float, y: float, side: float, count: int) -> list[str]:
    """A hundred places in a square, ten to a row. What fills them is the picture's subject."""
    out = []
    if what == "words":
        # A sheet, and on it every word somebody else said: the right answer is an empty sheet.
        out.append(f'<rect x="{x:.1f}" y="{y:.1f}" width="{side}" height="{side}" rx="{12 if side > 300 else 6}" fill="{SOFT}"/>')
        pad = side * 0.075
        wide = (side - 2 * pad) / (10 + 9 * 0.25)
        tall = wide * 0.6
        step_x, step_y = wide * 1.25, (side - 2 * pad - tall) / 9
        for i in range(count):
            row, col = divmod(i, 10)
            out.append(f'<rect x="{x + pad + col * step_x:.1f}" y="{y + pad + row * step_y:.1f}" width="{wide:.1f}" '
                       f'height="{tall:.1f}" rx="{radius(tall)}" fill="{INK}"/>')
        return out
    mark = side / (10 + 9 * 0.28)
    step = mark * 1.28
    for i in range(100):
        row, col = divmod(i, 10)
        left, top = x + col * step, y + row * step
        if i < 100 - count:
            out.append(f'<circle cx="{left + mark / 2:.1f}" cy="{top + mark / 2:.1f}" r="{mark / 2:.1f}" fill="{RED}"/>')
        elif what == "fix":
            edge = 3 if mark > 20 else 1.5
            out.append(f'<rect x="{left + edge / 2:.1f}" y="{top + edge / 2:.1f}" width="{mark - edge:.1f}" height="{mark - edge:.1f}" '
                       f'rx="{radius(mark)}" fill="{YELLOW}" stroke="{INK}" stroke-width="{edge}"/>')
        else:
            out.append(f'<rect x="{left:.1f}" y="{top:.1f}" width="{mark:.1f}" height="{mark:.1f}" rx="{radius(mark)}" fill="{INK}"/>')
    return out


def blocks(x: float, y: float, count: int, colour: str) -> list[str]:
    """A measured amount, in the same blocks and rows as a big field."""
    mark = BIG / (10 + 9 * 0.28)
    step = mark * 1.28
    return [f'<rect x="{x + (i % 10) * step:.1f}" y="{y + (i // 10) * step:.1f}" width="{mark:.1f}" height="{mark:.1f}" '
            f'rx="{radius(mark)}" fill="{colour}"/>' for i in range(count)]


def title_size(lang: str) -> int:
    """One size for the whole set: the largest at which every title fits its page."""
    kind, size = Type(), 100
    while max(kind.width(line, size, 800) for card in CARDS for line in card[lang]["title"]) > W - 2 * M:
        size -= 2
    return size


def draw(card: dict, lang: str, head: int) -> str:
    kind = Type()
    out: list[str] = []
    say = card[lang]

    def text(x: float, y: float, s: str, size: float, weight: int, fill: str = INK, anchor: str = "start") -> float:
        width = kind.width(s, size, weight)
        if size >= 60 and anchor == "start":
            x -= kind.lead(s, size, weight)
        gap = f' letter-spacing="{track(size, weight) * size:.2f}"' if track(size, weight) else ""
        out.append(f'<text x="{x:.1f}" y="{y:.1f}" font-size="{size}" font-weight="{weight}" fill="{fill}" '
                   f'text-anchor="{anchor}"{gap}>{esc(s)}</text>')
        return width

    def fits(width: float, room: float, what: str) -> None:
        if width > room:
            raise SystemExit(f"{card['file']}-{lang}: {what} is {width:.0f} wide and has {room:.0f}")

    # The mark and the name, as on the site.
    out.append(f'<svg x="{M}" y="66" width="48" height="48" viewBox="208 208 608 608">{MARK}</svg>')
    text(M + 62, 103, "openramble", 34, 800)
    text(W - M, 103, "0.52 · " + card["tag"][lang], 28, 700, GREY, "end")

    y = 252
    for line in say["title"]:
        text(M, y, line, head, 800)
        y += head * 1.08
    y -= head * 1.08

    # Who is on the left and who is on the right.
    left, right = (say["before"], say["after"]) if card["field"] == "engine" else (BEFORE[lang], AFTER[lang])
    y += 78
    for x, (name, sub) in zip(COLS, (left, right)):
        fits(text(x, y, name, 32, 800), BIG, name)
        fits(text(x, y + 36, sub, 26, 300, GREY), BIG, sub)
    y += 36 + 28

    if card["field"] == "engine":
        for label, unit, colour, was, now in say["rows"]:
            y += 84
            wide = text(M, y, label, 30, 700)
            text(M + wide + 14, y, "· " + unit, 26, 300, GREY)
            y += 26
            for x, (count, number, measure) in zip(COLS, (was, now)):
                out.extend(blocks(x, y, count, colour))
            y += 3 * BIG / (10 + 9 * 0.28) * 1.28 + 22 + kind.cap(128)
            for x, (count, number, measure) in zip(COLS, (was, now)):
                wide = text(x, y, number, 128, 800)
                text(x + wide + 10, y, measure, 48, 700)
            y += 30
        y += 84
        x = M
        for word in ("mac", "iphone", "windows", "linux"):
            wide = kind.width(word, 32, 700)
            out.append(f'<rect x="{x:.1f}" y="{y:.1f}" width="{wide + 56:.1f}" height="76" rx="6" fill="{INK}"/>')
            text(x + 28, y + 49, word, 32, 700, PAGE)
            x += wide + 56 + 12
    else:
        for x, (count, unit) in zip(COLS, (say["before"], say["after"])):
            out.extend(field(card["field"], x, y, BIG, count))
        y += BIG + 40 + kind.cap(170)
        for x, (count, unit) in zip(COLS, (say["before"], say["after"])):
            wide = text(x, y, str(count), 170, 800)
            for i, line in enumerate(unit):
                fits(x + wide + 14 + text(x + wide + 14, y - 38 * (len(unit) - 1 - i), line, 28, 300, GREY), x + BIG + 30, line)
        y += 62
        if "others" in say:
            others = say["others"]
            text(M, y, OTHERS[lang], 26, 700, GREY)
            y += 22
            side = 180 if len(others) <= 2 else 140
            room = (W - 2 * M) / len(others) if len(others) > 2 else BIG + 80
            for i, (count, (name, sub)) in enumerate(others):
                x = M + i * room
                out.extend(field(card["field"], x, y, side, count))
                tx = x + side + 18
                text(tx, y + kind.cap(76), str(count), 76, 800)
                fits(tx + text(tx, y + kind.cap(76) + 44, name, 26, 700), min(x + room - 12, W - M), name)
                if sub:
                    fits(tx + text(tx, y + kind.cap(76) + 76, sub, 22, 300, GREY), min(x + room - 12, W - M), sub)
        else:
            # What was measured: one recording where the language keeps changing.
            y += 24
            text(M, y, say["turns"], 26, 700, GREY)
            y += 26
            wide = (W - 2 * M - 13 * 8) / 14
            for i in range(14):
                x = M + i * (wide + 8)
                if i % 2 == 0:
                    out.append(f'<rect x="{x:.1f}" y="{y:.1f}" width="{wide:.1f}" height="76" rx="6" fill="{INK}"/>')
                else:
                    out.append(f'<rect x="{x + 1.5:.1f}" y="{y + 1.5:.1f}" width="{wide - 3:.1f}" height="73" rx="6" fill="{PAGE}" '
                               f'stroke="{INK}" stroke-width="3"/>')
                word = ("ru", "en")[i % 2] if lang == "ru" else ("en", "ru")[i % 2]
                text(x + wide / 2, y + 49, word, 30, 700, PAGE if i % 2 == 0 else INK, "middle")

    # The note, and where to get it.
    there = text(W - M, H - 62, "waiwai.is/ramble", 26, 700, INK, "end")
    out.append(f'<rect x="{W - M - there:.1f}" y="{H - 54}" width="{there:.1f}" height="2" fill="{INK}"/>')
    fits(text(M, H - 62, say["foot"], 24, 300, GREY), W - 2 * M - there - 32, "the note at the foot")

    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">'
            f'<style>{kind.css()}</style><rect width="{W}" height="{H}" fill="{PAGE}"/>' + "".join(out) + "</svg>")


def photograph(svg: Path, png: Path) -> None:
    """Headless Chrome with a profile of its own: no window, no focus change."""
    with tempfile.TemporaryDirectory(prefix="ramble-card.") as profile:
        subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run",
                        "--no-default-browser-check", f"--user-data-dir={profile}", "--allow-file-access-from-files",
                        f"--window-size={W},{H}", "--force-device-scale-factor=2", "--virtual-time-budget=4000",
                        f"--screenshot={png}", svg.as_uri()], check=False, capture_output=True)
    if not png.exists() or png.stat().st_size == 0:
        raise SystemExit(f"Chrome did not write {png}")


def main() -> int:
    only = set(sys.argv[1:]) or {"ru", "en"}
    for lang in ("ru", "en"):
        if lang not in only:
            continue
        head = title_size(lang)
        for card in CARDS:
            svg = HERE / f"{card['file']}-{lang}.svg"
            svg.write_text(draw(card, lang, head), encoding="utf-8")
            photograph(svg, svg.with_suffix(".png"))
            print(svg.with_suffix(".png").name)
    return 0


if __name__ == "__main__":
    sys.exit(main())
