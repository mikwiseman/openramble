#!/usr/bin/env python3
"""Unit tests for the OpenRamble AI plugin manifests and openramble-bridge.py."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

PLUGIN_ROOT = Path(__file__).resolve().parent.parent
REPO_ROOT = PLUGIN_ROOT.parent.parent
BRIDGE_SCRIPT = PLUGIN_ROOT / "scripts" / "openramble-bridge.py"


class PluginManifestTests(unittest.TestCase):
    def test_antigravity_manifest_uses_only_supported_fields(self) -> None:
        allowed = {
            "name",
            "displayName",
            "version",
            "description",
            "author",
            "homepage",
            "repository",
            "logo",
            "suggestedPrompts",
            "disabled",
        }
        data = json.loads((PLUGIN_ROOT / "plugin.json").read_text(encoding="utf-8"))
        self.assertEqual(data["name"], "openramble")
        self.assertTrue(set(data.keys()).issubset(allowed))
        self.assertEqual(len(data["suggestedPrompts"]), 3)
        self.assertTrue((PLUGIN_ROOT / data["logo"]).is_file())

    def test_claude_and_codex_manifests_and_marketplaces_are_valid(self) -> None:
        claude_plugin = json.loads((PLUGIN_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        codex_plugin = json.loads((PLUGIN_ROOT / ".codex-plugin" / "plugin.json").read_text(encoding="utf-8"))
        claude_mkt = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        codex_mkt = json.loads((REPO_ROOT / ".agents" / "plugins" / "marketplace.json").read_text(encoding="utf-8"))

        self.assertEqual(claude_plugin["name"], "openramble")
        self.assertEqual(codex_plugin["name"], "openramble")
        self.assertIn("openramble", claude_plugin["mcpServers"])
        self.assertIn("openramble", codex_plugin["mcpServers"])
        self.assertEqual(claude_plugin["mcpServers"]["openramble"]["command"], "python3")
        self.assertEqual(codex_plugin["mcpServers"]["openramble"]["command"], "python3")
        self.assertTrue((PLUGIN_ROOT / "scripts" / "openramble-mcp.py").is_file())
        self.assertEqual(claude_mkt["plugins"][0]["source"], "./plugins/openramble")
        self.assertEqual(codex_mkt["plugins"][0]["source"]["path"], "./plugins/openramble")

        for skill in ("openramble-personalize", "openramble-publish", "openramble-transcribe"):
            self.assertTrue((PLUGIN_ROOT / "skills" / skill / "SKILL.md").is_file(), f"missing skill {skill}")


class BridgeRuntimeTests(unittest.TestCase):
    def test_the_old_publishing_job_turns_itself_off(self) -> None:
        for command in ("disable", "run"):
            with self.subTest(command), tempfile.TemporaryDirectory() as home:
                job = Path(home) / "Library" / "LaunchAgents" / "is.waiwai.openramble.bridge.plist"
                job.parent.mkdir(parents=True)
                job.write_text("<plist/>", encoding="utf-8")
                page = Path(home) / ".openramble" / "bridge" / "artifacts" / "page.html"
                page.parent.mkdir(parents=True)
                page.write_text("made earlier", encoding="utf-8")

                def bridge(word: str) -> dict:
                    done = subprocess.run(
                        [sys.executable, str(BRIDGE_SCRIPT), word],
                        env={"HOME": home, "PATH": home},
                        capture_output=True,
                        text=True,
                        check=True,
                    )
                    return json.loads(done.stdout)

                self.assertTrue(bridge("status")["enabled"])
                self.assertEqual(bridge(command), {"enabled": False})
                self.assertFalse(job.exists())
                self.assertFalse(bridge("status")["enabled"])
                self.assertEqual(page.read_text(encoding="utf-8"), "made earlier")
                self.assertEqual(bridge(command), {"enabled": False})

    def test_nothing_in_the_plugin_promises_what_is_gone(self) -> None:
        gone = re.compile(r"auto(matic)?[- ]?(ally )?publish|--target|--qr\b|\bQR\b|Handoff|sync-phone|dictionary link", re.I)
        texts = [
            REPO_ROOT / ".claude-plugin" / "marketplace.json",
            REPO_ROOT / "docs" / "guide.md",
            *PLUGIN_ROOT.rglob("*.md"),
            *PLUGIN_ROOT.rglob("plugin.json"),
        ]
        for path in texts:
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                self.assertIsNone(gone.search(line), f"{path.relative_to(REPO_ROOT)}:{number}: {line}")

    def test_every_manifest_has_one_version(self) -> None:
        manifests = [PLUGIN_ROOT / folder / "plugin.json" for folder in ("", ".claude-plugin", ".codex-plugin")]
        versions = {json.loads(path.read_text(encoding="utf-8"))["version"] for path in manifests}
        market = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        versions |= {market["metadata"]["version"], market["plugins"][0]["version"]}
        self.assertEqual(len(versions), 1, versions)

    def test_install_plugin_is_idempotent_when_rerun_from_installed_copy(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_home = Path(tmp)
            env = dict(os.environ)
            env["HOME"] = str(fake_home)

            first = subprocess.run(
                [sys.executable, str(BRIDGE_SCRIPT), "install-plugin", "--all"],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            payload = json.loads(first.stdout)
            installed_script = fake_home / ".gemini" / "config" / "plugins" / "openramble" / "scripts" / "openramble-bridge.py"
            self.assertTrue(installed_script.is_file())
            self.assertEqual(len(payload["claude"]), 3)
            self.assertEqual(len(payload["codex"]), 3)

            # Re-running directly from the installed copy must not delete itself.
            second = subprocess.run(
                [sys.executable, str(installed_script), "install-plugin", "--all"],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertTrue(installed_script.is_file())
            self.assertEqual(len(json.loads(second.stdout)["codex"]), 3)

    def test_install_plugin_wires_stdio_mcp_configs_without_clobbering(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_home = Path(tmp)
            agy_dir = fake_home / ".gemini" / "config"
            agy_dir.mkdir(parents=True)
            agy_cfg = agy_dir / "mcp_config.json"
            agy_cfg.write_text(json.dumps({"mcpServers": {"other": {"command": "echo"}}}), encoding="utf-8")

            claude_cfg = fake_home / ".claude.json"
            claude_cfg.write_text(json.dumps({"theme": "dark", "mcpServers": {"existing": {"command": "cat"}}}), encoding="utf-8")

            codex_dir = fake_home / ".codex"
            codex_dir.mkdir(parents=True)
            codex_cfg = codex_dir / "config.toml"
            codex_cfg.write_text('model = "gpt-5"\n\n[mcp_servers.figma]\ncommand = "figma"\n', encoding="utf-8")

            env = dict(os.environ)
            env["HOME"] = str(fake_home)

            subprocess.run(
                [sys.executable, str(BRIDGE_SCRIPT), "install-plugin", "--all"],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            # Idempotent second run must not duplicate TOML sections.
            subprocess.run(
                [sys.executable, str(BRIDGE_SCRIPT), "install-plugin", "--all"],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )

            expected_mcp = str(agy_dir / "plugins" / "openramble" / "scripts" / "openramble-mcp.py")
            agy_data = json.loads(agy_cfg.read_text(encoding="utf-8"))
            self.assertIn("other", agy_data["mcpServers"])
            self.assertEqual(agy_data["mcpServers"]["openramble"]["command"], "python3")
            self.assertEqual(agy_data["mcpServers"]["openramble"]["args"], [expected_mcp])

            claude_data = json.loads(claude_cfg.read_text(encoding="utf-8"))
            self.assertEqual(claude_data["theme"], "dark")
            self.assertIn("existing", claude_data["mcpServers"])
            self.assertEqual(claude_data["mcpServers"]["openramble"]["type"], "stdio")
            self.assertEqual(claude_data["mcpServers"]["openramble"]["args"], [expected_mcp])

            codex_text = codex_cfg.read_text(encoding="utf-8")
            self.assertIn('model = "gpt-5"', codex_text)
            self.assertIn("[mcp_servers.figma]", codex_text)
            self.assertEqual(codex_text.count("[mcp_servers.openramble]"), 1)
            self.assertIn(f'args = ["{expected_mcp}"]', codex_text)


if __name__ == "__main__":
    unittest.main()
