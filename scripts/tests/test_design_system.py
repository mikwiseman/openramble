"""Keep design/system true to the code: what it names is there, and what is there it names."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
SYSTEM = ROOT / "design/system"
CONTROLS_CSS = "apps/desktop/ui/window/controls.css"
TOKENS_CSS = "apps/desktop/ui/tokens.css"
MAC_TOKENS = "apps/macos/OpenRamble/UI/Tokens.swift"
WINDOW_TYPE = "apps/macos/OpenRamble/UI/Window/WindowType.swift"

# The type of the window by its name on the Mac, and by its name on Windows and Linux.
SAME_TYPE = {
    "sentence": "sentence", "title": "title", "words": "words", "wordsLong": "long", "lead": "lead",
    "text": "text", "row": "row", "button": "button", "small": "small", "tiny": "tiny",
}
# What the shared files hold beside controls: helpers that nobody sees, and what a part has inside.
HELPERS = {
    "apps/desktop/ui/window/controls.js": {"announce", "isMenuOpen", "clock", "pageTitle", "scrollPage"},
    "apps/macos/OpenRamble/UI/Window/WindowControls.swift": {"FocusRing", "FlowRow", "SheetFade"},
}


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def in_code():
    """Every line of the tables "In code": the part, the names, and the file they are in."""
    for readme in sorted(SYSTEM.glob("parts/*/README.md")):
        for names, path in re.findall(r"^\| [^|]+ \| ((?:`[^`]+`(?:, )?)+) \| `([^`]+)` \|$", readme.read_text(encoding="utf-8"), re.M):
            yield readme.parent.name, re.findall(r"`([^`]+)`", names), path


class DesignSystemTests(unittest.TestCase):
    def test_every_part_has_its_words_and_its_preview(self):
        order = re.search(r"const ORDER = \[(.*?)\];", (SYSTEM / "make.mjs").read_text(encoding="utf-8"), re.S)[1]
        folders = sorted(path.name for path in (SYSTEM / "parts").iterdir())
        self.assertEqual(sorted(re.findall(r'"(\w+)"', order)), folders, "ORDER in make.mjs and the folders in parts/")
        shown = {part for part, _, _ in in_code()}
        for name in folders:
            with self.subTest(part=name):
                self.assertIn(name, shown, "its README.md does not say where it is in the code")
                preview = (SYSTEM / "parts" / name / "preview.html").read_text(encoding="utf-8")
                self.assertTrue(preview.startswith("<!-- @dsCard "), "the first line of preview.html names its group and its height")

    def test_what_a_part_names_is_in_the_code(self):
        for part, names, path in in_code():
            with self.subTest(part=part, path=path):
                self.assertTrue((ROOT / path).is_file(), f"{path} is gone: correct design/system/parts/{part}/README.md")
                for name in names:
                    self.assertRegex(read(path), rf"(?<![\w-]){re.escape(name)}(?![\w-])", f"{name} is gone from {path}: correct design/system/parts/{part}/README.md")

    def test_every_shared_control_belongs_to_a_part(self):
        for path, pattern in {
            "apps/desktop/ui/window/controls.js": r"^export (?:function|const) (\w+)",
            "apps/macos/OpenRamble/UI/Window/WindowControls.swift": r"^struct (\w+)",
        }.items():
            named = {name for _, names, where in in_code() if where == path for name in names} | HELPERS[path]
            for control in re.findall(pattern, read(path), re.M):
                self.assertIn(control, named, f"{control} in {path} is in no part: add it to one in design/system/parts, or make a part for it")

    def test_every_colour_says_what_it_is_for(self):
        tokens = json.loads(read("design/tokens.json"))
        notes = json.loads((SYSTEM / "notes.json").read_text(encoding="utf-8"))
        kebab = lambda name: re.sub(r"([a-z])(\d)", r"\1-\2", re.sub(r"([A-Z])", lambda letter: "-" + letter[1].lower(), name))
        there = {kebab(name) for name in tokens["colour"] if name[0] != "$"} | {"brand-" + kebab(name) for name in tokens["brand"] if name[0] != "$"}
        self.assertEqual(there, set(notes["colour"]) | set(notes["leftOut"]["names"]), "design/tokens.json and design/system/notes.json")

    def test_every_colour_in_tokens_is_painted_somewhere(self):
        tokens = json.loads(read("design/tokens.json"))
        notes = json.loads((SYSTEM / "notes.json").read_text(encoding="utf-8"))
        self.assertEqual(notes["leftOut"]["names"], [], "unused colours belong out of design/tokens.json")
        retired = {"red", "redRim", "blue", "green", "yellow", "yellowRim", "yellowEdge", "onYellow", "liveHi", "glassPress", "playback"}
        self.assertTrue(retired.isdisjoint(tokens["colour"]), f"retired colours returned: {retired & set(tokens['colour'])}")
        kebab = lambda name: re.sub(r"(?<=[a-z])(?=[A-Z0-9])", "-", name).lower()
        sources = []
        for sub in ("apps", "web", "design"):
            for path in (ROOT / sub).rglob("*"):
                if path.is_file() and path.suffix in {".swift", ".kt", ".css", ".html", ".js", ".mjs", ".xml"}:
                    if path.name in {"Tokens.swift", "BauspielTokens.kt", "tokens.css", "paper.xml"}:
                        continue
                    rel = str(path.relative_to(ROOT))
                    if any(part in rel for part in ("Tests/", "/tests/", "/test/", "/androidTest/")) or rel.startswith("design/system/"):
                        continue
                    sources.append(path.read_text(encoding="utf-8", errors="ignore"))
        blob = "\n".join(sources)
        for name in tokens["colour"]:
            if name.startswith("$"):
                continue
            kb = kebab(name)
            xml_name = kb.replace("-", "_")
            pattern = rf"(?:Palette|palette|UIPalette|NSPalette|WatchPalette)\.{re.escape(name)}\b|--{re.escape(kb)}\b|paper_{re.escape(xml_name)}\b"
            self.assertRegex(blob, pattern, f"colour {name} (--{kb}) is painted nowhere in shipping code")

    def test_the_window_writes_in_the_same_sizes_everywhere(self):
        tokens = json.loads(read("design/tokens.json"))
        window_type_src = read(WINDOW_TYPE)
        self.assertIn("typealias WindowType = Bauspiel.WindowType", window_type_src)
        self.assertIn("typealias WindowSize = Bauspiel.WindowSize", window_type_src)
        self.assertNotIn("static let sentence", window_type_src, "WindowType.swift must not duplicate values from design/tokens.json")
        self.assertNotRegex(read(CONTROLS_CSS), r"--w-(?:sentence|title|words|long|lead|text|row|button|small|tiny):", "controls.css must not duplicate --w-* type roles from tokens.css")

        mac_tokens = read(MAC_TOKENS)
        window_type_block = re.search(r"enum WindowType \{([\s\S]*?)\n    \}", mac_tokens)
        self.assertIsNotNone(window_type_block, "Bauspiel.WindowType missing from Mac Tokens.swift")
        mac = {name: (face, float(size), float(line)) for name, face, size, line in re.findall(r"static let (\w+) = Role\(face: \.(\w+), size: ([\d.]+), lineHeight: ([\d.]+)", window_type_block.group(1))}
        css = {name: (weight, float(rem) * 16, float(rem) * 16 * float(line)) for name, weight, rem, line in re.findall(r"--w-([\w-]+): (\d+) ([\d.]+)rem/([\d.]+)", read(TOKENS_CSS))}
        self.assertEqual(set(SAME_TYPE.values()), set(css), f"a size of type in {TOKENS_CSS} that the Mac has not")
        for name, other in SAME_TYPE.items():
            with self.subTest(type=name):
                self.assertEqual({"text": "400", "label": "500"}[mac[name][0]], css[other][0], "weight")
                self.assertAlmostEqual(mac[name][1], css[other][1], places=2, msg="size")
                self.assertAlmostEqual(mac[name][2], css[other][2], delta=0.1, msg="height of a line")

        window_size_block = re.search(r"enum WindowSize \{([\s\S]*?)\n    \}", mac_tokens)
        self.assertIsNotNone(window_size_block, "Bauspiel.WindowSize missing from Mac Tokens.swift")
        mac_sizes = {name: float(val) for name, val in re.findall(r"static let (\w+): CGFloat = ([\d.]+)", window_size_block.group(1))}
        css_sizes = {name: float(val) for name, val in re.findall(r"--(w-[\w-]+): ([\d.]+)px;", read(TOKENS_CSS))}
        desktop_css = "\n".join(read(path) for path in ("apps/desktop/ui/blocks.css", CONTROLS_CSS, "apps/desktop/ui/window/frame.css", "apps/desktop/ui/window/home.css"))
        for name, spec in tokens["window"]["size"].items():
            if name.startswith("$"):
                continue
            with self.subTest(size=name):
                self.assertEqual(mac_sizes.get(name), float(spec["value"]), f"Mac WindowSize.{name}")
                if "css" in spec:
                    self.assertEqual(css_sizes.get(spec["css"]), float(spec["value"]), f"tokens.css --{spec['css']}")
                    self.assertIn(f"var(--{spec['css']})", desktop_css, f"window CSS should read var(--{spec['css']})")

        notes = json.loads((SYSTEM / "notes.json").read_text(encoding="utf-8"))
        for group in ("space", "size", "radius"):
            for note_name, info in notes["size"][group].items():
                if "swift" in info:
                    self.assertEqual(mac_sizes.get(info["swift"]), float(info["value"].removesuffix("px")), note_name)
                if "in" in info:
                    sheet_path = (ROOT / "apps/desktop/ui/window" / info["in"][0]).resolve()
                    self.assertIn(info["in"][1], sheet_path.read_text(encoding="utf-8"), note_name)

    def test_pill_padding_matches_between_mac_and_desktop(self):
        swift = read("apps/macos/OpenRamble/UI/Window/WindowControls.swift")
        css = read("apps/desktop/ui/blocks.css")
        mac_match = re.search(r"style\.height > WindowSize\.pill \? (\d+) : (\d+)", swift)
        self.assertIsNotNone(mac_match, "could not find PillButtonStyle horizontal padding in WindowControls.swift")
        mac_large, mac_regular = int(mac_match.group(1)), int(mac_match.group(2))
        css_regular_match = re.search(r"\.pill\s*\{[^}]*padding:\s*\d+px\s+(\d+)px;", css, re.S)
        css_large_match = re.search(r"\.pill\.is-large\s*\{[^}]*padding-inline:\s*(\d+)px;", css, re.S)
        self.assertIsNotNone(css_regular_match, "could not find .pill horizontal padding")
        self.assertIsNotNone(css_large_match, "could not find .pill.is-large padding-inline")
        self.assertEqual(mac_regular, int(css_regular_match.group(1)), "regular pill horizontal padding")
        self.assertEqual(mac_large, int(css_large_match.group(1)), "large pill horizontal padding")

    def test_one_button_family_across_desktop_and_web(self):
        blocks = read("apps/desktop/ui/blocks.css")
        controls = read(CONTROLS_CSS)
        self.assertRegex(blocks, re.compile(r"^\.pill\s*\{", re.M), ".pill belongs in shared blocks.css")
        self.assertNotRegex(controls, re.compile(r"^\.pill\b", re.M), ".pill must not be duplicated in window/controls.css")
        for path in (
            "apps/desktop/ui/blocks.css",
            CONTROLS_CSS,
            "apps/desktop/ui/take.html",
            "web/ramble/index.html",
            "web/ramble/page.css",
            "web/ramble/app.js",
        ):
            text = read(path)
            self.assertNotRegex(text, r'(?:^|[^a-zA-Z0-9_-])\.btn(?![\w-])|class="[^"]*(?<![\w-])btn(?![\w-])|className\s*=\s*"[^"]*(?<![\w-])btn(?![\w-])', f"legacy .btn still present in {path}")
        self.assertIn('class="pill is-ink"', read("apps/desktop/ui/take.html"))
        self.assertIn('class="pill is-ink"', read("web/ramble/index.html"))

    def test_iphone_uses_new_grey_palette(self):
        old = re.compile(r"\b(?:Bauspiel\.(?:Palette|UIPalette)|Palette|WatchPalette)\.(page|card|soft|soft2|soft3|divider|grey)\b")
        used_new = set()
        new_re = re.compile(r"\b(?:Bauspiel\.(?:Palette|UIPalette)|Palette|WatchPalette)\.(ground|sheet|raised|well|wellHi|hairline|secondary)\b")
        files = list((ROOT / "apps/ios").rglob("*.swift")) + [
            ROOT / "design/Neutral.swift",
            ROOT / "design/LinePlayer.swift",
            ROOT / "design/ShapedText.swift",
        ]
        for path in sorted(files):
            if path.name == "Tokens.swift":
                continue
            text = path.read_text(encoding="utf-8")
            hit = old.search(text)
            self.assertIsNone(hit, f"old grey {hit.group(0) if hit else ''} still used in {path.relative_to(ROOT)}")
            used_new.update(new_re.findall(text))
        for role in ("ground", "sheet", "raised", "well", "wellHi", "hairline", "secondary"):
            self.assertIn(role, used_new, f"iPhone app should use {role}")
        # Check WatchPalette hex constants stay pinned to design/tokens.json dark values.
        tokens = json.loads(read("design/tokens.json"))
        watch = read("apps/ios/Watch/Shared/WatchPalette.swift")
        for token_name, const_name in (("ink", "inkHex"), ("caption", "captionHex"), ("raised", "raisedHex"), ("live", "liveHex")):
            expected = tokens["colour"][token_name]["dark"].lstrip("#").upper()
            self.assertIn(f"static let {const_name}: UInt32 = 0x{expected}", watch)

    def test_what_stands_over_words_lets_none_through(self):
        ui = "apps/ios/OpenRamble/UI/"
        for path, times in (("RecordControls.swift", 3), ("TakeView.swift", 1), ("TakeLine.swift", 1)):
            self.assertEqual(read(ui + path).count(".standsOverWords()"), times, f"{path}: a note over the words is opaque")
        modifier = re.search(r"struct OverWordsModifier.*?\n}\n", read(ui + "Blocks.swift"), re.S).group(0)
        self.assertIn(".background(Palette.raised, in: block)", modifier)
        take = read("apps/android/app/src/main/java/com/waiwai/openramble/ui/screens/TakeScreen.kt")
        playhead = re.search(r"private fun Playhead\(.*?\n}\n", take, re.S).group(0)
        self.assertIn(".background(palette.raised)", playhead)
        self.assertNotIn("palette.well", playhead)

    def test_material_on_android_lets_nothing_through(self):
        theme = read("apps/android/app/src/main/java/com/waiwai/openramble/ui/theme/BauspielTheme.kt")
        self.assertNotRegex(theme, r"= palette\.well(?:Hi)?,", "a dialog on well shows what is under it")
        for name in ("well", "wellHi"):
            self.assertIn(f"val {name}Surface = palette.{name}.compositeOver(palette.sheet)", theme)

    def test_the_picture_of_a_year_is_on_the_same_paper_everywhere(self):
        self.assertIn("Bauspiel.Palette.page\n", read("design/YearPicture.swift"))
        self.assertIn("{ page, ink, sun: sunHigh,", read("apps/desktop/ui/window/year.js"))
        android = "apps/android/app/src/main/java/com/waiwai/openramble/ui/"
        self.assertIn(".background(palette.page)", read(android + "components/Poster.kt"))
        self.assertIn("picture(paper = palette.page.toArgb())", read(android + "screens/NumbersScreen.kt"))

    def test_android_uses_new_grey_palette(self):
        old_kt = re.compile(r"\b(?:palette|BauspielPaletteCurrent|LightPalette|DarkPalette|LightContrastPalette|DarkContrastPalette)\.(page|card|soft|soft2|soft3|divider|grey)\b")
        new_kt = re.compile(r"\b(?:palette|BauspielPaletteCurrent|LightPalette|DarkPalette|LightContrastPalette|DarkContrastPalette)\.(ground|sheet|raised|well|wellHi|hairline|secondary)\b")
        used_new = set()
        android_root = ROOT / "apps/android/app/src/main"
        for path in sorted((android_root / "java").rglob("*.kt")):
            if path.name == "BauspielTokens.kt":
                continue
            text = path.read_text(encoding="utf-8")
            if path.parent.name + "/" + path.name in ("components/Poster.kt", "screens/NumbersScreen.kt"):
                # The paper of the picture of a year, the one place for `page`.
                self.assertEqual(text.count("palette.page"), 1, path.name)
                text = text.replace("palette.page", "", 1)
            hit = old_kt.search(text)
            self.assertIsNone(hit, f"old grey {hit.group(0) if hit else ''} still used in {path.relative_to(ROOT)}")
            used_new.update(new_kt.findall(text))
        for role in ("ground", "sheet", "raised", "well", "wellHi", "hairline", "secondary"):
            self.assertIn(role, used_new, f"Android app should use {role}")
        old_xml = re.compile(r"\bpaper_(page|card|soft|soft2|soft3|divider|grey)\b")
        for path in sorted((android_root / "res").rglob("*.xml")):
            text = path.read_text(encoding="utf-8")
            hit = old_xml.search(text)
            self.assertIsNone(hit, f"old XML colour {hit.group(0) if hit else ''} still used in {path.relative_to(ROOT)}")

    def test_focus_ring_uses_tokens_everywhere(self):
        tokens = json.loads(read("design/tokens.json"))
        self.assertEqual(tokens["line"]["focusRing"]["value"], 2)
        self.assertEqual(tokens["line"]["focusGap"]["value"], 3)
        controls = read(CONTROLS_CSS)
        self.assertRegex(
            controls,
            r":is\(\.window,\s*\.menu\)\s*:focus-visible\s*\{\s*outline:\s*var\(--line-focus-ring\)\s+solid\s+var\(--ink\);\s*outline-offset:\s*var\(--line-focus-gap\);\s*\}",
            "window focus ring must read --line-focus-ring and --line-focus-gap from tokens.css",
        )
        blocks = read("apps/desktop/ui/blocks.css")
        self.assertIn("outline: var(--line-focus-ring) solid var(--ink);", blocks)
        self.assertIn("outline-offset: var(--line-focus-gap);", blocks)
        mac = read("apps/macos/OpenRamble/UI/Window/WindowControls.swift")
        self.assertIn("Bauspiel.Line.focusGap", mac)
        self.assertIn("Bauspiel.Line.focusRing", mac)

    def test_windows_capsule_radius_matches_take_html(self):
        tokens = json.loads(read("design/tokens.json"))
        take = read("apps/desktop/ui/take.html")
        m = re.search(r"\.caps\s*\{[^}]*border-radius:\s*([^;]+);", take, re.S)
        self.assertIsNotNone(m, "could not find .caps border-radius in take.html")
        raw = m.group(1).strip()
        radii_by_css = {v["css"]: v["value"] for k, v in tokens["radius"].items() if not k.startswith("$")}
        var_m = re.fullmatch(r"var\(--([\w-]+)\)", raw)
        if var_m and var_m.group(1) in radii_by_css:
            drawn = radii_by_css[var_m.group(1)]
        elif var_m and var_m.group(1) == "size-capsule-radius":
            drawn = tokens["size"]["windows"]["capsuleRadius"]
        else:
            drawn = float(raw.removesuffix("px"))
        self.assertEqual(tokens["size"]["windows"]["capsuleRadius"], drawn, "Windows capsuleRadius token must match take.html .caps border-radius")

    def test_switch_tokens_match_platforms(self):
        tokens = json.loads(read("design/tokens.json"))
        for platform in ("windows", "linux"):
            sizes = tokens["size"][platform]
            self.assertEqual((sizes["switchWidth"], sizes["switchHeight"], sizes["switchInset"]), (42, 26, 4), platform)
        for key in ("switchWidth", "switchHeight", "switchInset"):
            self.assertNotIn(key, tokens["size"]["mac"], "Mac uses the system switch, not custom switch tokens")
        mac_blocks = read("apps/macos/OpenRamble/UI/Blocks.swift")
        self.assertRegex(mac_blocks, r"struct BlockSwitchStyle[\s\S]*?\.toggleStyle\(\.switch\)")
        controls = read(CONTROLS_CSS)
        self.assertIn("width: var(--size-switch-width);", controls)
        self.assertIn("height: var(--size-switch-height);", controls)
        self.assertIn("top: var(--size-switch-inset);", controls)
        android_blocks = read("apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Blocks.kt")
        self.assertIn("Bauspiel.Size.switchWidth", android_blocks)
        self.assertIn("Bauspiel.Size.switchHeight", android_blocks)
        self.assertIn("Bauspiel.Size.switchInset", android_blocks)


if __name__ == "__main__":
    unittest.main()
