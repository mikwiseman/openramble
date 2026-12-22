#!/usr/bin/env python3
"""Installs the OpenRamble plugin into Antigravity, Claude Code and Codex.

Ramble itself never goes online. This script copies the plugin's files into the
AI apps on this Mac and registers its MCP server there.

Earlier versions could also publish every recording by themselves, with a
launchd job. That is gone: a page is made when a person asks for one. The job
may still be there on a Mac where it was turned on, so `status` tells whether
it is, `disable` turns it off, and the job itself, when it next runs, does
nothing but that.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
from pathlib import Path
from typing import Any

LAUNCH_AGENT_LABEL = "is.waiwai.openramble.bridge"
LAUNCH_AGENT_PATH = Path("~/Library/LaunchAgents").expanduser() / f"{LAUNCH_AGENT_LABEL}.plist"


def find_openramble_cli() -> str | None:
    override = os.environ.get("OPENRAMBLE_CLI")
    if override and os.access(override, os.X_OK):
        return override
    for candidate in (
        shutil.which("openramble"),
        str(Path("~/.local/bin/openramble").expanduser()),
        "/Applications/OpenRamble.app/Contents/MacOS/openramble-cli",
    ):
        if candidate and os.access(candidate, os.X_OK):
            return candidate
    return None


def launchctl(*words: str) -> bool:
    try:
        return subprocess.run(["launchctl", *words], capture_output=True, check=False).returncode == 0
    except FileNotFoundError:
        return False


def the_old_job() -> str:
    return f"gui/{os.getuid()}/{LAUNCH_AGENT_LABEL}"


def cmd_disable(_: argparse.Namespace) -> int:
    LAUNCH_AGENT_PATH.unlink(missing_ok=True)
    print(json.dumps({"enabled": False}, indent=2), flush=True)
    # Last, because when the job itself runs this, it ends here.
    launchctl("bootout", the_old_job())
    return 0


def cmd_run(args: argparse.Namespace) -> int:
    """What the old job starts after a recording: it says so once and turns itself off."""
    if LAUNCH_AGENT_PATH.exists() and shutil.which("osascript"):
        words = "Ramble no longer publishes recordings by itself. Make a page from a recording when you want one."
        subprocess.run(
            ["osascript", "-e", f'display notification "{words}" with title "Ramble"'],
            capture_output=True,
            check=False,
        )
    return cmd_disable(args)


def cmd_status(_: argparse.Namespace) -> int:
    payload = {
        "enabled": LAUNCH_AGENT_PATH.exists(),
        "launchAgentLoaded": launchctl("print", the_old_job()),
        "cli": find_openramble_cli(),
    }
    print(json.dumps(payload, indent=2))
    return 0


def _atomic_write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = None
    if path.exists():
        mode = os.stat(path).st_mode & 0o777
    tmp = path.with_name(f".{path.name}.tmp-{os.getpid()}")
    tmp.write_text(text, encoding="utf-8")
    if mode is not None:
        os.chmod(tmp, mode)
    os.replace(tmp, path)


def _register_json_mcp_server(path: Path, entry: dict[str, Any]) -> bool:
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return False
        if not isinstance(data, dict):
            return False
    else:
        data = {}
    servers = data.get("mcpServers")
    if not isinstance(servers, dict):
        servers = {}
        data["mcpServers"] = servers
    servers["openramble"] = entry
    _atomic_write_text(path, json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    return True


def _register_codex_mcp_server(path: Path, mcp_script: str) -> bool:
    escaped = mcp_script.replace("\\", "\\\\").replace('"', '\\"')
    section = f'[mcp_servers.openramble]\ncommand = "python3"\nargs = ["{escaped}"]\n'
    existing = path.read_text(encoding="utf-8") if path.is_file() else ""
    pattern = re.compile(
        r"(?ms)^\[mcp_servers\.openramble\]\s*\n.*?(?=^\[|\Z)"
    )
    if pattern.search(existing):
        updated = pattern.sub(section, existing, count=1)
    else:
        sep = "" if not existing or existing.endswith("\n\n") else ("\n" if existing.endswith("\n") else "\n\n")
        updated = f"{existing}{sep}{section}"
    _atomic_write_text(path, updated)
    return True


def cmd_install_plugin(args: argparse.Namespace) -> int:
    plugin_root = Path(__file__).resolve().parent.parent
    skills_root = plugin_root / "skills"
    installed: dict[str, list[str]] = {"antigravity": [], "claude": [], "codex": [], "mcpConfigs": []}

    do_all = args.all or not (args.antigravity or args.claude or args.codex)

    if do_all or args.antigravity:
        agy_dest = Path("~/.gemini/config/plugins/openramble").expanduser()
        agy_dest.parent.mkdir(parents=True, exist_ok=True)
        if plugin_root.resolve() != agy_dest.resolve():
            if agy_dest.is_symlink() or agy_dest.exists():
                if agy_dest.is_symlink():
                    agy_dest.unlink()
                else:
                    shutil.rmtree(agy_dest)
            shutil.copytree(
                plugin_root,
                agy_dest,
                ignore=shutil.ignore_patterns("__pycache__", "*.pyc", "tests", ".DS_Store"),
            )
        bridge_bin = agy_dest / "scripts" / "openramble-bridge.py"
        if bridge_bin.is_file():
            os.chmod(bridge_bin, 0o755)
        mcp_bin = agy_dest / "scripts" / "openramble-mcp.py"
        if mcp_bin.is_file():
            os.chmod(mcp_bin, 0o755)
        installed["antigravity"].append(str(agy_dest))

    # Install stable CLI launchers at ~/.local/bin/openramble-bridge and
    # ~/.local/bin/openramble-mcp so every skill and MCP host finds them immediately.
    local_bin = Path("~/.local/bin").expanduser()
    local_bin.mkdir(parents=True, exist_ok=True)
    launcher = local_bin / "openramble-bridge"
    installed_script = Path("~/.gemini/config/plugins/openramble/scripts/openramble-bridge.py").expanduser()
    target_script = installed_script if installed_script.is_file() else Path(__file__).resolve()
    os.chmod(target_script, 0o755)
    if launcher.is_symlink() or launcher.exists():
        launcher.unlink()
    launcher.symlink_to(target_script)
    installed["bridgeCli"] = [str(launcher)]

    installed_mcp = Path("~/.gemini/config/plugins/openramble/scripts/openramble-mcp.py").expanduser()
    local_mcp = Path(__file__).resolve().parent / "openramble-mcp.py"
    target_mcp = installed_mcp if installed_mcp.is_file() else (local_mcp if local_mcp.is_file() else None)
    if target_mcp is not None:
        os.chmod(target_mcp, 0o755)
        mcp_launcher = local_bin / "openramble-mcp"
        if mcp_launcher.is_symlink() or mcp_launcher.exists():
            mcp_launcher.unlink()
        mcp_launcher.symlink_to(target_mcp)
        installed["mcpCli"] = [str(mcp_launcher)]

        mcp_path = str(target_mcp)
        if do_all or args.antigravity:
            agy_mcp = Path("~/.gemini/config/mcp_config.json").expanduser()
            if _register_json_mcp_server(agy_mcp, {"command": "python3", "args": [mcp_path]}):
                installed["mcpConfigs"].append(str(agy_mcp))
        if do_all or args.claude:
            claude_mcp = Path("~/.claude.json").expanduser()
            if _register_json_mcp_server(claude_mcp, {"type": "stdio", "command": "python3", "args": [mcp_path]}):
                installed["mcpConfigs"].append(str(claude_mcp))
        if do_all or args.codex:
            codex_mcp = Path("~/.codex/config.toml").expanduser()
            if _register_codex_mcp_server(codex_mcp, mcp_path):
                installed["mcpConfigs"].append(str(codex_mcp))

    if do_all or args.claude:
        claude_skills = Path("~/.claude/skills").expanduser()
        claude_skills.mkdir(parents=True, exist_ok=True)
        for skill_dir in sorted(skills_root.iterdir()):
            if not (skill_dir / "SKILL.md").is_file():
                continue
            dest = claude_skills / skill_dir.name
            if dest.is_symlink():
                dest.unlink()
            elif dest.exists():
                shutil.rmtree(dest)
            shutil.copytree(skill_dir, dest)
            installed["claude"].append(str(dest))

    if do_all or args.codex:
        codex_skills = Path("~/.agents/skills").expanduser()
        codex_skills.mkdir(parents=True, exist_ok=True)
        for skill_dir in sorted(skills_root.iterdir()):
            if not (skill_dir / "SKILL.md").is_file():
                continue
            dest = codex_skills / skill_dir.name
            if dest.is_symlink():
                dest.unlink()
            elif dest.exists():
                shutil.rmtree(dest)
            shutil.copytree(skill_dir, dest)
            installed["codex"].append(str(dest))

    print(json.dumps(installed, indent=2))
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="openramble-bridge")
    sub = parser.add_subparsers(dest="command", required=True, metavar="{install-plugin,status,disable}")

    p_install = sub.add_parser("install-plugin", help="Install the plugin into Antigravity, Claude Code and Codex")
    p_install.add_argument("--antigravity", action="store_true")
    p_install.add_argument("--claude", action="store_true")
    p_install.add_argument("--codex", action="store_true")
    p_install.add_argument("--all", action="store_true")
    p_install.set_defaults(func=cmd_install_plugin)

    p_status = sub.add_parser("status", help="Tell whether an old publishing job is still on this Mac")
    p_status.set_defaults(func=cmd_status)

    p_disable = sub.add_parser("disable", help="Turn the old publishing job off")
    p_disable.set_defaults(func=cmd_disable)

    p_run = sub.add_parser("run")
    p_run.set_defaults(func=cmd_run)

    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
