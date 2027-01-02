#!/usr/bin/env python3
"""Tests for scripts/names-from-chats.py (invented and public product names only)."""

from __future__ import annotations

import ast
import datetime as dt
import importlib.util
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import sysconfig
import tempfile
import unittest

PLUGIN_ROOT = Path(__file__).resolve().parent.parent
SCRIPT = PLUGIN_ROOT / "scripts" / "names-from-chats.py"


def _load_mod():
    spec = importlib.util.spec_from_file_location("names_from_chats_mod", SCRIPT)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


MOD = _load_mod()


def _iso(days_ago: int, h: int = 10, m: int = 0) -> str:
    t = dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=days_ago)
    return t.replace(hour=h, minute=m, second=0, microsecond=0).strftime("%Y-%m-%dT%H:%M:%SZ")


def _touch(path: Path, days_ago: int) -> None:
    ts = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=days_ago)).timestamp()
    os.utime(path, (ts, ts))


def _write_claude(home: Path, cid: str, turns: list[tuple[str, str]], days_ago: int = 2, subagent: bool = False) -> Path:
    d = home / ".claude" / "projects" / "-Users-dev-proj" / ("subagents" if subagent else "")
    d.mkdir(parents=True, exist_ok=True)
    p = d / f"{cid}.jsonl"
    lines = [
        json.dumps({"type": r, "timestamp": _iso(days_ago, 10 + i % 10, i), "message": {"role": r, "content": t if r == "user" else [{"type": "text", "text": t}]}}, ensure_ascii=False)
        for i, (r, t) in enumerate(turns)
    ]
    p.write_text("\n".join(lines) + "\n", encoding="utf-8")
    _touch(p, days_ago)
    return p


def _write_codex(home: Path, cid: str, turns: list[tuple[str, str]], days_ago: int = 2, source: object = "cli", archived: bool = False) -> Path:
    when = dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=days_ago)
    d = (home / ".codex" / "archived_sessions") if archived else (home / ".codex" / "sessions" / f"{when.year:04d}" / f"{when.month:02d}" / f"{when.day:02d}")
    d.mkdir(parents=True, exist_ok=True)
    p = d / f"rollout-{when.strftime('%Y-%m-%d')}-{cid}.jsonl"
    st = _iso(days_ago)
    lines = [json.dumps({"timestamp": st, "type": "session_meta", "payload": {"id": cid, "source": source, "timestamp": st}}, ensure_ascii=False)]
    for i, (r, t) in enumerate(turns):
        pt = "input_text" if r == "user" else "output_text"
        lines.append(json.dumps({"timestamp": _iso(days_ago, 11 + i % 10, i), "type": "response_item", "payload": {"type": "message", "role": r, "content": [{"type": pt, "text": t}]}}, ensure_ascii=False))
    p.write_text("\n".join(lines) + "\n", encoding="utf-8")
    _touch(p, days_ago)
    return p


def _write_agy(home: Path, cid: str, turns: list[tuple[str, str]], days_ago: int = 2, has_user: bool = True, cli_dir: bool = False) -> Path:
    folder = "antigravity-cli" if cli_dir else "antigravity"
    d = home / ".gemini" / folder / "brain" / cid / ".system_generated" / "logs"
    d.mkdir(parents=True, exist_ok=True)
    p = d / "transcript.jsonl"
    lines = []
    for i, (r, t) in enumerate(turns):
        st = _iso(days_ago, 12 + i % 10, i)
        if r == "user" and has_user:
            lines.append(json.dumps({"source": "USER", "type": "USER_INPUT", "created_at": st, "content": f"<USER_REQUEST>\n{t}\n</USER_REQUEST>"}, ensure_ascii=False))
        else:
            lines.append(json.dumps({"source": "MODEL", "type": "PLANNER_RESPONSE", "created_at": st, "content": t}, ensure_ascii=False))
    p.write_text("\n".join(lines) + "\n", encoding="utf-8")
    _touch(p, days_ago)
    return p


def _run(home: Path, *extra: str, stdin_text: str | None = None, check: bool = True) -> subprocess.CompletedProcess:
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
    return subprocess.run(
        [sys.executable, "-B", str(SCRIPT), "--home", str(home), *extra],
        input=stdin_text, env=env, capture_output=True, text=True, check=check,
    )


def _parse_rows(text: str) -> list[tuple[str, int, int, int]]:
    rows = []
    for ln in text.splitlines():
        name, bp, days, apps = ln.split("\t")
        rows.append((name, int(bp), int(days), int(apps)))
    return rows


class NamesFromChatsTests(unittest.TestCase):
    def test_line_limit_stdlib_only_and_zero_network(self) -> None:
        src = SCRIPT.read_text(encoding="utf-8")
        self.assertLess(len(src.splitlines()), 450)
        banned = {"urllib", "http", "socket", "ssl", "ftplib", "smtplib", "requests", "httpx", "aiohttp"}
        if hasattr(sys, "stdlib_module_names"):
            stdlib = set(sys.stdlib_module_names)
        else:
            stdlib = set(sys.builtin_module_names) | {"__future__"}
            for key in ("stdlib", "platstdlib"):
                d = Path(sysconfig.get_paths().get(key, ""))
                if d.is_dir():
                    stdlib.update(it.stem if it.suffix == ".py" else it.name for it in d.iterdir())
                dyn = d / "lib-dynload"
                if dyn.is_dir():
                    stdlib.update(it.name.split(".")[0] for it in dyn.iterdir())
        for node in ast.walk(ast.parse(src)):
            mods = [a.name.split(".")[0] for a in node.names] if isinstance(node, ast.Import) else ([node.module.split(".")[0]] if isinstance(node, ast.ImportFrom) and node.module else [])
            for m in mods:
                self.assertNotIn(m, banned)
                self.assertIn(m, stdlib)

    def test_each_app_ai_filter_and_app_count(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            _write_claude(home, "c1", [("user", "check WaiMesa and ClaudeOnly today"), ("assistant", "AssistantOnlyGhost mentioned")], days_ago=1)
            _write_claude(home, "sub", [("user", "SubagentGhost")], subagent=True)
            _write_codex(home, "x1", [("user", "check WaiMesa and CodexOnly today"), ("assistant", "CodexAsstGhost")], days_ago=2)
            _write_codex(home, "x-arch", [("user", "check ArchivedName today")], days_ago=3, archived=True)
            _write_codex(home, "x-exec", [("user", "ExecGhost")], source="exec")
            _write_codex(home, "x-sub", [("user", "CodexSubGhost")], source={"subagent": {"thread_spawn": {}}})
            _write_agy(home, "a1", [("user", "check WaiMesa and AgyOnly today"), ("assistant", "AgyAsstGhost")], days_ago=3)
            _write_agy(home, "a2", [("user", "check AgyCliName today")], days_ago=2, cli_dir=True)
            _write_agy(home, "a-auto", [("assistant", "AutoGhost")], has_user=False)

            rows = _parse_rows(_run(home).stdout)
            by_name = {n: (bp, d, a) for n, bp, d, a in rows}
            self.assertEqual(by_name["WaiMesa"], (3, 3, 3))
            for keep in ("ClaudeOnly", "CodexOnly", "ArchivedName", "AgyOnly", "AgyCliName"):
                self.assertEqual(by_name[keep][2], 1)
            for ghost in ("AssistantOnlyGhost", "SubagentGhost", "CodexAsstGhost", "ExecGhost", "CodexSubGhost", "AgyAsstGhost", "AutoGhost"):
                self.assertNotIn(ghost, by_name)

            # Repeatable --app filters apps cleanly.
            only_two = {n for n, _, _, _ in _parse_rows(_run(home, "--app", "claude", "--app", "codex").stdout)}
            self.assertIn("ClaudeOnly", only_two)
            self.assertIn("CodexOnly", only_two)
            self.assertNotIn("AgyOnly", only_two)

    def test_every_keep_filter_and_dictionary_exclusion(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            secret = "sk-proj-AbCdEf1234567890XyZ987654"
            msg = (
                "I'll test macOS, iPhone, WaiMesa, Кронтех, Κωνσταντίνος, K9, GPT4, GPT-4o, Claude Code, Google Cloud Platform. "
                "Don't keep zelvira or we're or it's. "
                "HalfOk HalfOk halfok halfok; TooSmall TooSmall toosmall toosmall toosmall; "
                "macOS macOS macos macos; LowCamel LowCamel lowcamel lowcamel lowcamel; "
                "Good Notes Good Notes good notes good notes good notes. "
                "Four words drop: New York Times Magazine and How To Build Great Apps. "
                "Digits drop: K99, v12, SHA256, 2026, Node20. "
                "Underscore and slash drop: My_Class, foo_bar, A/B, TCP/IP, Users/dev/PathGhost. "
                f"Dict drop: KnownApp, KNOWNAPP, Vercel. Secret {secret} and https://example.com/UrlGhost."
            )
            _write_claude(home, "f1", [("user", msg)], days_ago=1)
            dic = home / "dict.json"
            dic.write_text(json.dumps({"openRambleDictionary": 1, "replacements": [
                {"spoken": "knownapp", "written": "KnownApp"},
                {"spoken": "vercell", "written": "Vercel"},
            ]}), encoding="utf-8")

            names = {n for n, _, _, _ in _parse_rows(_run(home, "--dictionary", str(dic)).stdout)}
            for keep in ("macOS", "iPhone", "WaiMesa", "Кронтех", "Κωνσταντίνος", "K9", "GPT4", "GPT-4o", "Claude Code", "Google Cloud Platform", "HalfOk"):
                self.assertIn(keep, names, f"missing kept name: {keep}")
            for drop in (
                "I'll", "Don't", "zelvira", "TooSmall", "LowCamel", "Good Notes",
                "New York Times Magazine", "New York Times", "How To Build Great Apps", "How To Build",
                "K99", "v12", "SHA256", "2026", "Node20",
                "My_Class", "My", "Class", "foo_bar", "A/B", "TCP/IP", "PathGhost",
                "KnownApp", "Vercel", secret, "UrlGhost",
            ):
                self.assertNotIn(drop, names, f"filtered item leaked: {drop}")

    def test_days_come_before_mentions_and_top_300(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            # Alpha: 15 mentions on 1 day; Gamma: 10 on 1 day; Beta: 6 on 4 days.
            _write_claude(home, "o1", [("user", "say " + ", ".join(["Alpha"] * 15 + ["Gamma"] * 10 + ["Beta"] * 2))], days_ago=1)
            _write_claude(home, "o2", [("user", "check Beta, check Beta")], days_ago=2)
            _write_claude(home, "o3", [("user", "check Beta")], days_ago=3)
            _write_claude(home, "o4", [("user", "check Beta")], days_ago=4)
            # A prompt a script sent 400 times in one night.
            for n in range(10):
                _write_agy(home, f"burst{n}", [("user", "please obey the Krelmatic rule")] * 40, days_ago=1)
            rows = _parse_rows(_run(home).stdout)
            self.assertEqual([r[0] for r in rows[:4]], ["Beta", "Krelmatic", "Alpha", "Gamma"])
            self.assertEqual(rows[0], ("Beta", 6, 4, 1))

            # Default --top is 300.
            extra = ", ".join(f"SynthName{chr(65 + i // 26)}{chr(65 + i % 26)}x" for i in range(330))
            _write_codex(home, "many", [("user", extra)], days_ago=1)
            self.assertEqual(len(_run(home).stdout.splitlines()), 300)
            self.assertEqual(len(_run(home, "--top", "15").stdout.splitlines()), 15)

    def test_the_first_word_of_a_sentence_is_no_name(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            _write_claude(home, "s1", [("user", "Otherwise stop. Compare both. Otherwise wait.\nReply soon. We met Zelvira there. Zelvira left. WaiMesa is ready.")])
            self.assertEqual({r[0] for r in _parse_rows(_run(home).stdout)}, {"Zelvira", "WaiMesa"})

    def test_private_files_days_all_new_history_and_platform_paths(self) -> None:
        self.assertEqual(MOD.names_state_dir(platform="darwin", env={}, home=Path("/U/a")), Path("/U/a/Library/Application Support/OpenRamble/Names"))
        self.assertEqual(MOD.names_state_dir(platform="win32", env={}, home=Path("/U/a")), Path("/U/a/AppData/Local/OpenRamble/Names"))
        self.assertEqual(MOD.names_state_dir(platform="linux", env={}, home=Path("/U/a")), Path("/U/a/.local/share/openramble/Names"))

        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            p1 = _write_claude(home, "c1", [("user", "please check Zelvira private sentence")], days_ago=2)
            _write_claude(home, "old", [("user", "please check OldEraName")], days_ago=120)
            hist = home / "history.json"
            hist.write_text("[]", encoding="utf-8")
            out_file = home / "list.txt"

            res = _run(home, "--days", "90", "--history", str(hist), "--out", str(out_file))
            self.assertEqual(res.stdout, "")
            self.assertEqual({n for n, _, _, _ in _parse_rows(out_file.read_text(encoding="utf-8"))}, {"Zelvira"})
            if os.name == "posix":
                self.assertEqual(stat.S_IMODE(out_file.stat().st_mode), 0o600)
                st_file = MOD.names_state_dir(home=home) / "state.json"
                self.assertEqual(stat.S_IMODE(st_file.parent.stat().st_mode), 0o700)
                self.assertEqual(stat.S_IMODE(st_file.stat().st_mode), 0o600)
                self.assertNotIn("private sentence", st_file.read_text(encoding="utf-8"))

            # Append a turn and scan incrementally with --new (no double count).
            with open(p1, "a", encoding="utf-8") as fh:
                fh.write(json.dumps({"type": "user", "timestamp": _iso(1), "message": {"role": "user", "content": "also check Krovanex"}}) + "\n")
            rows_new = dict((n, bp) for n, bp, _, _ in _parse_rows(_run(home, "--new").stdout))
            self.assertEqual(rows_new["Zelvira"], 1)
            self.assertEqual(rows_new["Krovanex"], 1)

            # --all includes 120-day-old chat.
            self.assertIn("OldEraName", {n for n, _, _, _ in _parse_rows(_run(home, "--all").stdout)})

    def test_import_file_take_and_refusals(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            imp = home / "import.json"
            # Refuses missing pair flag or run before any scan.
            self.assertNotEqual(_run(home, "--import-file", str(imp), check=False).returncode, 0)
            self.assertNotEqual(_run(home, "--import-file", str(imp), "--take", "-", stdin_text="WaiMesa\n", check=False).returncode, 0)
            self.assertFalse(imp.exists())

            _write_claude(home, "c1", [("user", "check WaiMesa, Krovanex, Zelvira, Thalorix, Mirendel, Vexolabs")], days_ago=1)
            dic = home / "dict.json"
            dic.write_text(json.dumps({"openRambleDictionary": 1, "replacements": [{"spoken": f"Old{chr(65 + i // 26)}{chr(65 + i % 26)}x", "written": f"Old{chr(65 + i // 26)}{chr(65 + i % 26)}x"} for i in range(247)] + [{"spoken": f"misheard {i}", "written": "OldAAx"} for i in range(40)]}), encoding="utf-8")
            _run(home, "--dictionary", str(dic))

            # Refuses unknown name not in last printed list.
            bad = _run(home, "--dictionary", str(dic), "--import-file", str(imp), "--take", "-", stdin_text="WaiMesa\nInventedGhost\n", check=False)
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("InventedGhost", bad.stderr)
            self.assertFalse(imp.exists())

            # Refuses too many (247 + 4 = 251 > 250), even if --dictionary omitted on take (remembered from scan).
            too_many = _run(home, "--import-file", str(imp), "--take", "-", stdin_text="WaiMesa\nKrovanex\nZelvira\nThalorix\n", check=False)
            self.assertNotEqual(too_many.returncode, 0)
            self.assertFalse(imp.exists())

            # Accepts exact fit (247 + 3 = 250) from stdin and from file, with spoken == written and 0600 mode.
            take_file = home / "take.txt"
            take_file.write_text("WaiMesa\nKrovanex\nZelvira\nWaiMesa\n", encoding="utf-8")
            _run(home, "--dictionary", str(dic), "--import-file", str(imp), "--take", str(take_file))
            if os.name == "posix":
                self.assertEqual(stat.S_IMODE(imp.stat().st_mode), 0o600)
            data = json.loads(imp.read_text(encoding="utf-8"))
            self.assertEqual(data["openRambleDictionary"], 1)
            self.assertEqual(data["replacements"], [
                {"spoken": "WaiMesa", "written": "WaiMesa", "allowsPhoneticMatching": False},
                {"spoken": "Krovanex", "written": "Krovanex", "allowsPhoneticMatching": False},
                {"spoken": "Zelvira", "written": "Zelvira", "allowsPhoneticMatching": False},
            ])
            # Also works from stdin ("-").
            imp2 = home / "import2.json"
            _run(home, "--dictionary", str(dic), "--import-file", str(imp2), "--take", "-", stdin_text="WaiMesa\n")
            self.assertEqual(json.loads(imp2.read_text(encoding="utf-8"))["replacements"], [{"spoken": "WaiMesa", "written": "WaiMesa", "allowsPhoneticMatching": False}])

    def test_no_crash_on_broken_lines_and_huge_lines(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            p = _write_claude(home, "broken", [("user", "check BeforeBroken today")], days_ago=1)
            with open(p, "ab") as fh:
                fh.write(b"{not valid json\n")
                fh.write(b'{"type":"user","message":42}\n')
                fh.write(b"[1, 2, 3]\n")
                fh.write(b"\xff\xfe\"user\" bad utf8\n")
                fh.write(b'{"type":"user","message":{"role":"user","content":"' + (b"a" * 2_500_000) + b'"}}\n')
                fh.write((json.dumps({"type": "user", "timestamp": _iso(1), "message": {"role": "user", "content": "check AfterBroken today"}}) + "\n").encode("utf-8"))
            # Codex file with broken first line must not crash started_by_another_ai.
            cp = home / ".codex" / "archived_sessions" / "broken.jsonl"
            cp.parent.mkdir(parents=True, exist_ok=True)
            cp.write_bytes(b"{broken first line\n" + (json.dumps({"timestamp": _iso(1), "type": "response_item", "payload": {"type": "message", "role": "user", "content": "check CodexAfterBroken"}}) + "\n").encode("utf-8"))

            names = {n for n, _, _, _ in _parse_rows(_run(home).stdout)}
            self.assertEqual(names, {"BeforeBroken", "AfterBroken", "CodexAfterBroken"})


if __name__ == "__main__":
    unittest.main()
