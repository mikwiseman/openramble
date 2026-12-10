#!/usr/bin/env python3
"""Automated stdio JSON-RPC 2.0 tests for plugins/openramble/scripts/openramble-mcp.py."""

from __future__ import annotations

import ast
import json
import os
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

PLUGIN_ROOT = Path(__file__).resolve().parent.parent
MCP_SCRIPT = PLUGIN_ROOT / "scripts" / "openramble-mcp.py"

FORBIDDEN_NETWORK_IMPORTS = {
    "socket",
    "ssl",
    "http",
    "urllib",
    "ftplib",
    "smtplib",
    "poplib",
    "imaplib",
    "xmlrpc",
    "asyncio",
    "socketserver",
    "requests",
    "httpx",
    "aiohttp",
    "websockets",
}


def write_pcm_wav(path: Path, sample_rate: int = 16000, duration_seconds: float = 2.5) -> None:
    num_samples = int(round(sample_rate * duration_seconds))
    data_bytes = num_samples * 2
    byte_rate = sample_rate * 2
    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        36 + data_bytes,
        b"WAVE",
        b"fmt ",
        16,
        1,
        1,
        sample_rate,
        byte_rate,
        2,
        16,
        b"data",
        data_bytes,
    )
    path.write_bytes(header + b"\x00" * data_bytes)


def rpc_session(messages: list[dict[str, Any]], env: dict[str, str], framing: str = "jsonl") -> list[dict[str, Any]]:
    raw_in = bytearray()
    for msg in messages:
        encoded = json.dumps(msg, separators=(",", ":")).encode("utf-8")
        if framing == "lsp":
            raw_in.extend(f"Content-Length: {len(encoded)}\r\n\r\n".encode("ascii"))
            raw_in.extend(encoded)
        else:
            raw_in.extend(encoded + b"\n")

    proc = subprocess.run(
        [sys.executable, str(MCP_SCRIPT)],
        input=bytes(raw_in),
        env=env,
        capture_output=True,
        check=True,
        timeout=15,
    )
    assert proc.stderr == b"", f"unexpected stderr: {proc.stderr.decode('utf-8', 'replace')}"
    out = proc.stdout
    responses: list[dict[str, Any]] = []
    if framing == "lsp":
        pos = 0
        while pos < len(out):
            sep = out.index(b"\r\n\r\n", pos)
            header = out[pos:sep].decode("ascii")
            length = int(header.split(":", 1)[1].strip())
            body_start = sep + 4
            body_end = body_start + length
            responses.append(json.loads(out[body_start:body_end].decode("utf-8")))
            pos = body_end
    else:
        for line in out.decode("utf-8").splitlines():
            if line.strip():
                responses.append(json.loads(line))
    return responses


class MCPServerNetworkBoundaryTests(unittest.TestCase):
    def test_mcp_server_has_zero_network_imports_or_third_party_deps(self) -> None:
        tree = ast.parse(MCP_SCRIPT.read_text(encoding="utf-8"))
        imported: set[str] = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    imported.add(alias.name.split(".")[0])
            elif isinstance(node, ast.ImportFrom) and node.module:
                imported.add(node.module.split(".")[0])
        self.assertTrue(
            imported.isdisjoint(FORBIDDEN_NETWORK_IMPORTS),
            f"network imports found: {imported & FORBIDDEN_NETWORK_IMPORTS}",
        )
        # Every import must belong to Python 3 stdlib.
        stdlib = set(sys.stdlib_module_names)
        self.assertTrue(imported.issubset(stdlib), f"non-stdlib imports: {imported - stdlib}")


class MCPServerEndToEndTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.support = self.root / "support"
        self.history_dir = self.support / "OpenRamble" / "History"
        self.recordings_dir = self.support / "OpenRamble" / "Recordings"
        self.history_dir.mkdir(parents=True)
        self.recordings_dir.mkdir(parents=True)

        # Fixture audio file (3.5 s PCM WAV) to verify duration inference from WAV header
        self.audio_name = "aaaa1111-2222-3333-4444-555555555555.wav"
        write_pcm_wav(self.history_dir / self.audio_name, sample_rate=16000, duration_seconds=3.5)

        # Fixture history.json using Apple Reference Date timestamps (like Swift JSONEncoder)
        # 2026-12-10T09:00:00Z -> unix 1796893200 -> apple 818586000
        self.history_entries = [
            {
                "id": "11111111-1111-1111-1111-111111111111",
                "date": 818586000.0,
                "text": "Deploy communities cluster with old off and open rumble billing service.",
                "audioFileName": self.audio_name,
                "isKept": True,
                "appCategory": "codeEditor",
                "appName": "Cursor",
                "language": "en",
            },
            {
                "id": "22222222-2222-2222-2222-222222222222",
                "date": 818585000.0,
                "text": "Review field context terms and dictation overlay before shipping v4.",
                "audioFileName": None,
                "isKept": False,
                "appCategory": "terminal",
                "durationSeconds": 12.4,
                "language": "en",
                "appName": "Ghostty",
            },
            {
                "id": "33333333-3333-3333-3333-333333333333",
                "date": 818584000.0,
                "text": "Проверь вай комбинатор и опен рамбл на длинных диктовках.",
                "audioFileName": None,
                "isKept": False,
                "appCategory": "messaging",
                "durationSeconds": 8.0,
                "language": "ru",
                "appName": "Telegram",
            },
        ]
        (self.history_dir / "history.json").write_text(
            json.dumps(self.history_entries, indent=2, ensure_ascii=False),
            encoding="utf-8",
        )

        # Fixture meetings
        self.meeting_id_new = "aaaaaaaa-1111-2222-3333-444444444444"
        self.meeting_id_old = "bbbbbbbb-1111-2222-3333-444444444444"
        for rec_id, title, started, dur, state, utterances in [
            (
                self.meeting_id_new,
                "V4 Architecture Sync",
                "2026-12-10T08:00:00Z",
                645.0,
                "complete",
                [
                    {"start": 2.0, "end": 7.0, "speakerID": "SPEAKER_00", "text": "Zero cap offline dictation passed."},
                    {"start": 10.0, "end": 16.0, "speakerID": "SPEAKER_01", "text": "Stdio MCP keeps the network surface clean."},
                ],
            ),
            (
                self.meeting_id_old,
                "Draft Scratchpad",
                "2026-12-09T14:00:00Z",
                120.0,
                "pending",
                [],
            ),
        ]:
            mdir = self.recordings_dir / rec_id
            mdir.mkdir(parents=True)
            (mdir / "meta.json").write_text(
                json.dumps(
                    {
                        "id": rec_id,
                        "title": title,
                        "startedAt": started,
                        "duration": dur,
                        "isMeeting": True,
                        "isImported": False,
                        "captureKind": "audio",
                        "transcriptionState": state,
                        "speakerNames": {"SPEAKER_00": "Mik", "SPEAKER_01": "Alex"},
                        "summary": {
                            "overview": "Reviewed v4 CLI, MCP, and long takes.",
                            "decisions": ["Keep MCP stdio-only"],
                            "actionItems": ["Verify 1-hour takes"],
                            "openQuestions": [],
                        }
                        if state == "complete"
                        else None,
                    }
                ),
                encoding="utf-8",
            )
            (mdir / "transcript.json").write_text(
                json.dumps({"utterances": utterances}),
                encoding="utf-8",
            )

        # Fixture empty baseline dictionary file so tests do not touch real Mac defaults
        self.dict_path = self.root / "dictionary.json"
        self.dict_path.write_text(
            json.dumps({"openRambleDictionary": 1, "replacements": [], "snippets": []}),
            encoding="utf-8",
        )

        self.env = dict(os.environ)
        self.env["OPENRAMBLE_SUPPORT_ROOT"] = str(self.support)
        self.env["OPENRAMBLE_DICTIONARY_PATH"] = str(self.dict_path)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_initialize_tools_list_and_all_five_tools_over_jsonl_stdio(self) -> None:
        # Build 18 project terms where 4 are already right in the take and 14 are misheard,
        # proving personalize_verify reports "18 of 18 project terms fixed" (4 before -> 18 after).
        project_pairs = [
            ("communities", "Kubernetes"),
            ("old off", "OAuth"),
            ("open rumble", "OpenRamble"),
            ("fast conformer", "FastConformer"),
            ("parakeet", "Parakeet"),
            ("graph ql", "GraphQL"),
            ("post gress", "PostgreSQL"),
            ("type script", "TypeScript"),
            ("swift eye", "SwiftEye"),
            ("wai pay", "WaiPay"),
            ("wai goals", "WaiGoals"),
            ("giga am", "GigaAM"),
            ("core audio", "CoreAudio"),
            ("metal shader", "MetalShader"),
            ("DictationCore", "DictationCore"),
            ("LocalASR", "LocalASR"),
            ("FieldContextTerms", "FieldContextTerms"),
            ("WAVWriter", "WAVWriter"),
        ]
        assert len(project_pairs) == 18
        replay_takes = [
            "Deploy communities with old off and open rumble on fast conformer and parakeet.",
            "Wire graph ql, post gress, type script, swift eye, wai pay, wai goals, giga am.",
            "Audit core audio, metal shader, DictationCore, LocalASR, FieldContextTerms, WAVWriter.",
        ]

        requests = [
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {},
                    "clientInfo": {"name": "test-client", "version": "1.0"},
                },
            },
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "ping"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "last_dictation", "arguments": {}}},
            {
                "jsonrpc": "2.0",
                "id": 5,
                "method": "tools/call",
                "params": {"name": "search_dictations", "arguments": {"query": "overlay field", "limit": 5}},
            },
            {
                "jsonrpc": "2.0",
                "id": 6,
                "method": "tools/call",
                "params": {"name": "list_meetings", "arguments": {"completed_only": True}},
            },
            {
                "jsonrpc": "2.0",
                "id": 7,
                "method": "tools/call",
                "params": {"name": "get_meeting", "arguments": {"id": "latest", "format": "markdown"}},
            },
            {
                "jsonrpc": "2.0",
                "id": 8,
                "method": "tools/call",
                "params": {
                    "name": "personalize_verify",
                    "arguments": {
                        "replacements": [{"spoken": s, "written": w} for s, w in project_pairs],
                        "takes": replay_takes,
                        "expected_terms": [w for _, w in project_pairs],
                        "collision_corpus": ["The team shipped the release yesterday without issues."],
                    },
                },
            },
        ]

        responses = rpc_session(requests, self.env, framing="jsonl")
        self.assertEqual([r["id"] for r in responses], [1, 2, 3, 4, 5, 6, 7, 8])

        # 1. initialize
        init_res = responses[0]["result"]
        self.assertEqual(init_res["protocolVersion"], "2025-03-26")
        self.assertEqual(init_res["serverInfo"]["name"], "openramble")

        # 2. ping
        self.assertEqual(responses[1]["result"], {})

        # 3. tools/list
        tool_names = [t["name"] for t in responses[2]["result"]["tools"]]
        self.assertEqual(
            tool_names,
            ["last_dictation", "search_dictations", "list_meetings", "get_meeting", "personalize_verify"],
        )

        # 4. last_dictation
        last = responses[3]["result"]["structuredContent"]
        self.assertTrue(last["found"])
        self.assertEqual(last["app"], "Cursor")
        self.assertEqual(last["language"], "en")
        self.assertEqual(last["durationSeconds"], 3.5)
        self.assertEqual(last["timestamp"], "2026-12-10T09:00:00Z")
        self.assertIn("communities", last["text"])

        # 5. search_dictations (multi-token out-of-order match)
        search = responses[4]["result"]["structuredContent"]
        self.assertEqual(search["count"], 1)
        self.assertEqual(search["results"][0]["app"], "Ghostty")
        self.assertEqual(search["results"][0]["durationSeconds"], 12.4)

        # 6. list_meetings (completed_only=True filters out pending draft)
        meetings = responses[5]["result"]["structuredContent"]
        self.assertEqual(meetings["count"], 1)
        self.assertEqual(meetings["meetings"][0]["id"], self.meeting_id_new)
        self.assertEqual(meetings["meetings"][0]["title"], "V4 Architecture Sync")

        # 7. get_meeting (latest markdown)
        meeting = responses[6]["result"]["structuredContent"]
        self.assertEqual(meeting["id"], self.meeting_id_new)
        self.assertEqual(meeting["utteranceCount"], 2)
        self.assertIn("# V4 Architecture Sync", meeting["content"])
        self.assertIn("Mik:", meeting["content"])
        self.assertIn("Keep MCP stdio-only", meeting["content"])

        # 8. personalize_verify (18 of 18 project terms fixed)
        verify = responses[7]["result"]["structuredContent"]
        self.assertEqual(verify["summary"], "18 of 18 project terms fixed")
        self.assertEqual(verify["beforeMatched"], 4)
        self.assertEqual(verify["afterMatched"], 18)
        self.assertEqual(verify["newlyFixed"], 14)
        self.assertEqual(verify["takesReplayed"], 3)
        self.assertEqual(verify["changedTakes"], 3)
        self.assertTrue(verify["safeToImport"])
        self.assertEqual(verify["collisions"], [])

    def test_personalize_verify_replays_saved_history_and_flags_unsafe_triggers(self) -> None:
        # Replays directly from fixture history.json (including Cyrillic phonetic/exact rules)
        requests = [
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {
                    "name": "personalize_verify",
                    "arguments": {
                        "replacements": [
                            {"spoken": "communities", "written": "Kubernetes"},
                            {"spoken": "old off", "written": "OAuth"},
                            {"spoken": "вай комбинатор", "written": "Wai Combinator"},
                            {"spoken": "опен рамбл", "written": "OpenRamble"},
                            {"spoken": "way", "written": "WaiCorp"},
                        ],
                        "collision_corpus": ["Find a way to ship cleanly."],
                    },
                },
            }
        ]
        responses = rpc_session(requests, self.env, framing="lsp")
        verify = responses[0]["result"]["structuredContent"]
        self.assertEqual(verify["source"], "history")
        self.assertEqual(verify["takesReplayed"], 3)
        self.assertEqual(verify["afterMatched"], 4)  # Kubernetes, OAuth, Wai Combinator, OpenRamble
        self.assertFalse(verify["safeToImport"])
        self.assertEqual(len(verify["unsafeCandidates"]), 1)
        self.assertEqual(verify["unsafeCandidates"][0]["spoken"], "way")
        self.assertEqual(verify["unsafeCandidates"][0]["recommended"]["noAcousticBoost"], True)
        self.assertEqual(verify["unsafeCandidates"][0]["recommended"]["allowsPhoneticMatching"], False)
        self.assertEqual(len(verify["collisions"]), 1)

    def test_unknown_method_and_invalid_tool_errors(self) -> None:
        requests = [
            {"jsonrpc": "2.0", "id": 10, "method": "does/not/exist"},
            {"jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": {"name": "get_meeting", "arguments": {"id": "zzzz"}}},
        ]
        responses = rpc_session(requests, self.env)
        self.assertEqual(responses[0]["error"]["code"], -32601)
        self.assertTrue(responses[1]["result"]["isError"])
        self.assertIn("No recording matches", responses[1]["result"]["content"][0]["text"])


if __name__ == "__main__":
    unittest.main()
