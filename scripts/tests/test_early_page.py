#!/usr/bin/env python3
"""docs/early, the page where people get the first early version of Ramble.

GitHub Pages serves only `docs`, so the page has copies of the desktop app's
look. After a change of the look: scripts/tests/test_early_page.py --copy
"""

from __future__ import annotations

import re
import shutil
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = ROOT / "docs/early"
LOOK = ROOT / "apps/desktop/ui"
COPIES = {
    PAGE / name: LOOK / name
    for name in ("tokens.css", "blocks.css", "appearance.js", "field.js", "reeds.js", "fonts/Onest-Regular.woff2",
                 "fonts/Onest-Medium.woff2", "fonts/Onest-Bold.woff2", "fonts/Onest-OFL.txt")
} | {PAGE / "mark.svg": ROOT / "web/ramble/mark.svg"}


class EarlyPage(unittest.TestCase):
    def setUp(self) -> None:
        self.html = (PAGE / "index.html").read_text(encoding="utf-8")

    def test_it_looks_like_ramble(self) -> None:
        for copy, original in COPIES.items():
            self.assertEqual(copy.read_bytes(), original.read_bytes(), f"{copy.name} differs: run this file with --copy")

    def test_every_file_it_names_is_there(self) -> None:
        """A phone and a Mac tell `Page.js` from `page.js`, and so does GitHub."""
        named = re.findall(r'<(?:link|script)[^>]* (?:href|src)="(?!https:)([^"]+)"', self.html)
        named += re.findall(r'from "\./([^"]+)"', (PAGE / "page.js").read_text(encoding="utf-8"))
        self.assertIn("../appcast.xml", named)
        for name in named:
            self.assertTrue((PAGE / name).exists(), name)

    def test_it_asks_nobody_else(self) -> None:
        policy = re.search(r'Content-Security-Policy"\s+content="([^"]+)"', self.html)
        assert policy
        self.assertTrue(policy[1].startswith("default-src 'none'"))
        self.assertNotIn("http", policy[1])

    def test_the_way_back_to_us_is_the_same_as_in_the_app(self) -> None:
        app = (ROOT / "apps/macos/OpenRamble/System/EarlyAccess.swift").read_text(encoding="utf-8")
        address = re.search(r'address = "([^"]+)"', app)
        channel = re.search(r'channel = "([^"]+)"', app)
        assert address and channel
        self.assertIn(f"mailto:{address[1]}?", self.html)
        self.assertIn("template=early.yml", self.html)
        self.assertIn(f'version.channel === "{channel[1]}"', (PAGE / "feed.js").read_text(encoding="utf-8"))
        self.assertIn("id: version", (ROOT / ".github/ISSUE_TEMPLATE/early.yml").read_text(encoding="utf-8"))


if __name__ == "__main__":
    if sys.argv[1:] == ["--copy"]:
        for copy, original in COPIES.items():
            copy.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(original, copy)
    else:
        unittest.main()
