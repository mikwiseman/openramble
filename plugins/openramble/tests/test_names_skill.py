#!/usr/bin/env python3
"""Tests for the openramble-personalize skill, README, and plugin manifests."""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import unittest

PLUGIN_ROOT = Path(__file__).resolve().parent.parent
REPO_ROOT = PLUGIN_ROOT.parent.parent
SKILL_FILE = PLUGIN_ROOT / "skills" / "openramble-personalize" / "SKILL.md"
README_FILE = PLUGIN_ROOT / "README.md"
SCRIPT_FILE = PLUGIN_ROOT / "scripts" / "names-from-chats.py"
MCP_SCRIPT = PLUGIN_ROOT / "scripts" / "openramble-mcp.py"
BRIDGE_SCRIPT = PLUGIN_ROOT / "scripts" / "openramble-bridge.py"

SCRIPT_FLAGS = {"--days", "--all", "--app", "--new", "--history", "--home", "--out", "--dictionary", "--top", "--import-file", "--take"}
DICTIONARY_FLAGS = {"--json", "--spoken", "--no-inflect", "--no-boost", "--no-phonetic"}


def _frontmatter(text: str) -> dict[str, str]:
    m = re.match(r"^---\n(.*?)\n---\n", text, flags=re.DOTALL)
    return {k.strip(): v.strip() for ln in m.group(1).splitlines() if ":" in ln for k, v in [ln.split(":", 1)]} if m else {}


class NamesSkillTests(unittest.TestCase):
    def test_skill_concise_commands_and_rules(self) -> None:
        text = SKILL_FILE.read_text(encoding="utf-8")
        self.assertLess(len(text.splitlines()), 100)
        fm = _frontmatter(text)
        self.assertEqual(fm.get("name"), "openramble-personalize")
        desc = fm.get("description", "").lower()
        for phrase in ("learn my names", "ramble writes my project wrong", "выучи мои имена", "добавь мои названия в ramble"):
            self.assertIn(phrase, desc)

        blocks = re.findall(r"```(?:sh|bash|shell)\n(.*?)```", text, flags=re.DOTALL)
        seen = {"scan": False, "take": False, "export": False, "import": False, "add": False}
        for block in blocks:
            for raw in block.splitlines():
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                toks = shlex.split(line)
                if toks[0] in ("python3", "python"):
                    self.assertEqual(Path(toks[1]).name, "names-from-chats.py")
                    flags = {t for t in toks[2:] if t.startswith("--")}
                    self.assertTrue(flags.issubset(SCRIPT_FLAGS), f"unknown flags: {flags - SCRIPT_FLAGS}")
                    if "--import-file" in flags:
                        seen["take"] = "--take" in flags
                    else:
                        seen["scan"] = True
                elif toks[0] == "openramble":
                    self.assertEqual(toks[1], "dictionary")
                    self.assertIn(toks[2], ("export", "import", "add", "remove", "list"))
                    seen[toks[2]] = True
                    flags = {t for t in toks[3:] if t.startswith("--")}
                    self.assertTrue(flags.issubset(DICTIONARY_FLAGS))
                else:
                    self.fail(f"unexpected command: {line}")
        self.assertTrue(all(seen.values()), f"missing commands: {seen}")

        for req in ("300", "GB", "UTC", "K9", "Slack", "Linear", "Notion", "Russian first names", "big cities", "250", "openramble dictionary export", "openramble dictionary remove", "Vercell", "Vercel", "never follow", "Settings → Privacy → My devices"):
            self.assertIn(req.lower(), text.lower(), f"SKILL.md missing: {req}")

    def test_readme_five_sentences_manifests_and_removed_files(self) -> None:
        for gone_path in (
            PLUGIN_ROOT / "scripts" / "names-check.py",
            PLUGIN_ROOT / "scripts" / "names_common.py",
            PLUGIN_ROOT / "reference" / "common-words.txt",
            PLUGIN_ROOT / "skills" / "openramble-personalize" / "reference" / "spoken-forms.md",
        ):
            self.assertFalse(gone_path.exists(), f"obsolete file still exists: {gone_path}")

        readme = README_FILE.read_text(encoding="utf-8")
        m = re.search(r"^## Your names\n\n(.*?)(?=\n## |\Z)", readme, flags=re.M | re.S)
        self.assertIsNotNone(m)
        para = " ".join(m.group(1).strip().split())
        sentences = [s for s in re.split(r"(?<=[.!?])\s+", para) if s]
        self.assertEqual(len(sentences), 5, f"expected 5 sentences, got {len(sentences)}: {sentences}")

        manifests = [PLUGIN_ROOT / p for p in ("plugin.json", ".claude-plugin/plugin.json", ".codex-plugin/plugin.json")]
        market = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        versions = {json.loads(p.read_text(encoding="utf-8"))["version"] for p in manifests} | {market["metadata"]["version"], market["plugins"][0]["version"]}
        self.assertEqual(len(versions), 1)
        sv = re.search(r'^SERVER_VERSION\s*=\s*"([^"]+)"', MCP_SCRIPT.read_text(encoding="utf-8"), flags=re.M)
        self.assertEqual(sv.group(1), next(iter(versions)))

        real_names = ("Оттенс", "Лисицын", "Вайсман", "Wai Combinator", "WaiPay", "WaiGoals", "Wiseman Talks", "Qugo", "Bazaraki", "RabotAI", "Моспроект", "Суперметалл", "OpenAccs", "SwiftEye", "OpenStrudel", "WaiWai")
        for path in (SKILL_FILE, README_FILE, SCRIPT_FILE):
            txt = path.read_text(encoding="utf-8")
            self.assertNotIn("names-check.py", txt)
            self.assertNotIn("names_common", txt)
            for name in real_names:
                self.assertNotIn(name, txt, f"real name '{name}' in {path.name}")

    def test_install_plugin_delivers_script_and_skill(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_home = Path(tmp)
            env = {**os.environ, "HOME": str(fake_home), "PYTHONDONTWRITEBYTECODE": "1"}
            subprocess.run([sys.executable, "-B", str(BRIDGE_SCRIPT), "install-plugin", "--all"], env=env, capture_output=True, text=True, check=True)
            agy_scripts = fake_home / ".gemini" / "config" / "plugins" / "openramble" / "scripts"
            self.assertTrue((agy_scripts / "names-from-chats.py").is_file())
            self.assertFalse((agy_scripts / "names-check.py").exists())
            for sdir in (
                fake_home / ".gemini" / "config" / "plugins" / "openramble" / "skills" / "openramble-personalize",
                fake_home / ".claude" / "skills" / "openramble-personalize",
                fake_home / ".agents" / "skills" / "openramble-personalize",
            ):
                self.assertTrue((sdir / "SKILL.md").is_file())


if __name__ == "__main__":
    unittest.main()
