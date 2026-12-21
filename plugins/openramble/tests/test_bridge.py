#!/usr/bin/env python3
"""Unit tests for the OpenRamble AI plugin manifests and openramble-bridge.py."""

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

PLUGIN_ROOT = Path(__file__).resolve().parent.parent
REPO_ROOT = PLUGIN_ROOT.parent.parent
BRIDGE_SCRIPT = PLUGIN_ROOT / "scripts" / "openramble-bridge.py"


def load_bridge_module():
    spec = importlib.util.spec_from_file_location("openramble_bridge", BRIDGE_SCRIPT)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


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
    def setUp(self) -> None:
        self.bridge = load_bridge_module()

    def test_extract_published_url_prefers_marker(self) -> None:
        output = "Working on https://example.com/draft\nPUBLISHED_URL: https://sites.example.com/meeting-42.\n"
        self.assertEqual(self.bridge.extract_published_url(output), "https://sites.example.com/meeting-42")

    def test_render_local_page_and_bridge_run_idempotency(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            support_root = tmp_path / "support"
            bridge_dir = tmp_path / "bridge"
            rec_id = "11111111-2222-3333-4444-555555555555"
            rec_dir = support_root / "OpenRamble" / "Recordings" / rec_id
            rec_dir.mkdir(parents=True)

            (rec_dir / "meta.json").write_text(
                json.dumps(
                    {
                        "id": rec_id,
                        "title": "Design <Sync> & Review",
                        "startedAt": "2026-12-02T18:00:00Z",
                        "duration": 125.0,
                        "transcriptionState": "complete",
                        "isMeeting": True,
                        "speakerNames": {"SPEAKER_00": "Mik"},
                        "summary": {
                            "overview": "Aligned on zero-cloud dictionary sync.",
                            "decisions": ["Ship universal plugin"],
                            "actionItems": ["Mik to test on iPhone"],
                            "openQuestions": [],
                        },
                    }
                ),
                encoding="utf-8",
            )
            (rec_dir / "transcript.json").write_text(
                json.dumps(
                    {
                        "utterances": [
                            {"start": 1.2, "end": 4.5, "speakerID": "SPEAKER_00", "text": "Let's ship <script>no</script> clean."}
                        ]
                    }
                ),
                encoding="utf-8",
            )

            env = dict(os.environ)
            env["OPENRAMBLE_SUPPORT_ROOT"] = str(support_root)
            env["OPENRAMBLE_BRIDGE_DIR"] = str(bridge_dir)

            # First run publishes the new recording to local-page
            proc = subprocess.run(
                [sys.executable, str(BRIDGE_SCRIPT), "run", "--target", "local-page", "--no-notify"],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            payload = json.loads(proc.stdout)
            self.assertEqual(payload["id"], rec_id)
            self.assertEqual(payload["target"], "local-page")
            html_path = Path(payload["localPath"])
            self.assertTrue(html_path.is_file())

            rendered = html_path.read_text(encoding="utf-8")
            self.assertIn("Design &lt;Sync&gt; &amp; Review", rendered)
            self.assertNotIn("<script>no</script>", rendered)
            self.assertIn("Ship universal plugin", rendered)
            self.assertNotIn("http://", rendered)
            self.assertNotIn("https://", rendered)

            # Second run with no new recordings is a clean no-op
            proc2 = subprocess.run(
                [sys.executable, str(BRIDGE_SCRIPT), "run", "--target", "local-page", "--no-notify"],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertEqual(proc2.stdout.strip(), "")

            # History reports the published link
            hist = subprocess.run(
                [sys.executable, str(BRIDGE_SCRIPT), "history", "--json"],
                env=env,
                capture_output=True,
                text=True,
                check=True,
            )
            items = json.loads(hist.stdout)
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]["url"], html_path.as_uri())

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
