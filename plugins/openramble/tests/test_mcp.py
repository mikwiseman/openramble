#!/usr/bin/env python3
"""Automated stdio JSON-RPC 2.0 tests for plugins/openramble/scripts/openramble-mcp.py."""

from __future__ import annotations

import ast
import importlib.util
import json
import os
import struct
import subprocess
import sys
import sysconfig
import tempfile
import unittest
from pathlib import Path
from typing import Any

PLUGIN_ROOT = Path(__file__).resolve().parent.parent
MCP_SCRIPT = PLUGIN_ROOT / "scripts" / "openramble-mcp.py"


def load_mcp_module() -> Any:
    spec = importlib.util.spec_from_file_location("openramble_mcp_test_mod", MCP_SCRIPT)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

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
        # Every import must belong to Python 3 stdlib (works on Python 3.9+ too).
        if hasattr(sys, "stdlib_module_names"):
            stdlib = set(sys.stdlib_module_names)
        else:
            stdlib = set(sys.builtin_module_names) | {"__future__"}
            stdlib_dir = Path(sysconfig.get_paths()["stdlib"])
            if stdlib_dir.is_dir():
                for item in stdlib_dir.iterdir():
                    if item.suffix == ".py":
                        stdlib.add(item.stem)
                    elif item.is_dir() and (item / "__init__.py").is_file():
                        stdlib.add(item.name)
            platstdlib = Path(sysconfig.get_paths().get("platstdlib", "")) / "lib-dynload"
            if platstdlib.is_dir():
                for item in platstdlib.iterdir():
                    stdlib.add(item.name.split(".")[0])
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
        # proving personalize_verify counts the 4 that were right before apart from the 18 after.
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
        plugin = json.loads((Path(__file__).resolve().parents[1] / "plugin.json").read_text())
        self.assertEqual(init_res["serverInfo"]["version"], plugin["version"])

        # 2. ping
        self.assertEqual(responses[1]["result"], {})

        # 3. tools/list
        tool_names = [t["name"] for t in responses[2]["result"]["tools"]]
        self.assertEqual(
            tool_names,
            [
                "last_dictation",
                "search_dictations",
                "list_meetings",
                "get_meeting",
                "search_meetings",
                "search",
                "listen",
                "personalize_verify",
            ],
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

        # 8. personalize_verify
        verify = responses[7]["result"]["structuredContent"]
        self.assertEqual(verify["summary"], "18 of 18 terms come out right, 4 did before")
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


class SearchMeetingsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.recordings_dir = self.root / "Recordings"
        self.recordings_dir.mkdir(parents=True)

        self.rec_newest = "33333333-aaaa-bbbb-cccc-000000000003"
        self.rec_middle = "22222222-aaaa-bbbb-cccc-000000000002"
        self.rec_oldest = "11111111-aaaa-bbbb-cccc-000000000001"
        self.rec_empty = "44444444-aaaa-bbbb-cccc-000000000004"

        self._write_recording(
            self.rec_newest,
            {
                "id": self.rec_newest,
                "title": "Q4 Launch Sync",
                "startedAt": "2026-12-10T10:30:00Z",
                "duration": 300.0,
                "isMeeting": True,
                "transcriptionState": "complete",
                "speakerNames": {"SPEAKER_00": "Mik", "SPEAKER_01": "Анна"},
            },
            [
                {"channel": "microphone", "start": 1.0, "end": 4.5, "speakerID": "SPEAKER_00", "text": "Let us review the release checklist."},
                {"channel": "system", "start": 5.0, "end": 11.2, "speakerID": "SPEAKER_01", "text": "Биллинг и деплой прошли проверку на Windows и Linux."},
                {"channel": "microphone", "start": 12.0, "end": 18.0, "speakerID": "SPEAKER_00", "text": "Great, roadmap stays green for Friday."},
                {"channel": "system", "start": 25.0, "end": 30.5, "speakerID": "SPEAKER_01", "text": "Ο λόγος της καθυστέρησης λύθηκε πλήρως."},
                {"channel": "microphone", "start": 40.0, "end": 46.25, "text": "Roadmap milestone two ships right after."},
            ],
        )

        # Apple Reference Date for 2026-12-08T15:00:00Z:
        # 2026-12-08T15:00:00Z unix = 1796742000 -> apple = 818434800
        self._write_recording(
            self.rec_middle,
            {
                "id": self.rec_middle,
                "title": "Architecture Review",
                "startedAt": 818434800.0,
                "duration": 210.0,
                "isMeeting": True,
                "transcriptionState": "complete",
                "speakerNames": {},
            },
            [
                {"channel": "microphone", "start": 0.5, "end": 3.0, "text": "Welcome everyone to the call."},
                {"channel": "system", "start": 4.0, "end": 9.5, "text": "We should revisit the roadmap and offline биллинг limits."},
                {"channel": "microphone", "start": 10.0, "end": 14.0, "text": "Agreed, let us keep everything local."},
            ],
        )

        self._write_recording(
            self.rec_oldest,
            {
                "id": self.rec_oldest,
                "title": "Early Kickoff",
                "startedAt": "2026-12-01T09:00:00Z",
                "duration": 90.0,
                "isMeeting": True,
                "transcriptionState": "complete",
                "speakerNames": {"SPEAKER_02": "Alex"},
            },
            [
                {"channel": "system", "start": 3.0, "end": 8.0, "speakerID": "SPEAKER_02", "text": "Initial roadmap draft is ready for review."},
            ],
        )

        # Empty recording (no utterances)
        self._write_recording(
            self.rec_empty,
            {
                "id": self.rec_empty,
                "title": "Silent Draft",
                "startedAt": "2026-12-09T12:00:00Z",
                "duration": 5.0,
                "transcriptionState": "none",
            },
            [],
        )

        # Malformed recordings: missing transcript, invalid meta.json, invalid transcript.json, bad utterance entries
        missing_tx = self.recordings_dir / "55555555-no-transcript"
        missing_tx.mkdir()
        (missing_tx / "meta.json").write_text(
            json.dumps({"id": "55555555-no-transcript", "title": "No Transcript", "startedAt": "2026-12-10T01:00:00Z"}),
            encoding="utf-8",
        )

        corrupt_meta = self.recordings_dir / "66666666-corrupt-meta"
        corrupt_meta.mkdir()
        (corrupt_meta / "meta.json").write_text("{not valid json", encoding="utf-8")
        (corrupt_meta / "transcript.json").write_text(json.dumps({"utterances": [{"text": "roadmap"}]}), encoding="utf-8")

        corrupt_tx = self.recordings_dir / "77777777-corrupt-tx"
        corrupt_tx.mkdir()
        (corrupt_tx / "meta.json").write_text(
            json.dumps({"id": "77777777-corrupt-tx", "title": "Corrupt Transcript", "startedAt": "2026-12-10T02:00:00Z"}),
            encoding="utf-8",
        )
        (corrupt_tx / "transcript.json").write_text("{{broken", encoding="utf-8")

        malformed_rows = self.recordings_dir / "88888888-malformed-rows"
        malformed_rows.mkdir()
        (malformed_rows / "meta.json").write_text(
            json.dumps({"id": "88888888-malformed-rows", "title": "Odd Rows", "startedAt": "2026-12-05T08:00:00Z"}),
            encoding="utf-8",
        )
        (malformed_rows / "transcript.json").write_text(
            json.dumps(
                {
                    "utterances": [
                        "not-a-dict",
                        {"text": "   "},
                        {"start": "nan", "end": None, "channel": "system", "text": "Fallback timing check."},
                    ]
                }
            ),
            encoding="utf-8",
        )

        # Hidden directory and stray file inside recordings root must be ignored
        (self.recordings_dir / ".hidden-temp").mkdir()
        (self.recordings_dir / ".last-completed").write_text("12345", encoding="utf-8")

        self.env = dict(os.environ)
        self.env["OPENRAMBLE_RECORDINGS_ROOT"] = str(self.recordings_dir)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _write_recording(self, rec_id: str, meta: dict[str, Any], utterances: list[dict[str, Any]]) -> None:
        mdir = self.recordings_dir / rec_id
        mdir.mkdir(parents=True)
        (mdir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
        (mdir / "transcript.json").write_text(json.dumps({"utterances": utterances}, ensure_ascii=False), encoding="utf-8")

    def _call_search(self, arguments: dict[str, Any], framing: str = "jsonl") -> dict[str, Any]:
        responses = rpc_session(
            [{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "search_meetings", "arguments": arguments}}],
            self.env,
            framing=framing,
        )
        self.assertEqual(len(responses), 1)
        return responses[0]["result"]

    def test_keyword_search_english_cyrillic_and_greek_with_surrounding_context(self) -> None:
        # English case-insensitive search across multiple recordings
        en_res = self._call_search({"query": "ROADMAP"})
        self.assertFalse(en_res["isError"])
        data = en_res["structuredContent"]
        self.assertEqual(data["count"], 4)
        self.assertEqual(data["total_matches"], 4)
        # Sorted newest recording first, chronological within same recording
        self.assertEqual(
            [(m["recording_id"], m["start_seconds"]) for m in data["matches"]],
            [
                (self.rec_newest, 12.0),
                (self.rec_newest, 40.0),
                (self.rec_middle, 4.0),
                (self.rec_oldest, 3.0),
            ],
        )
        first = data["matches"][0]
        self.assertEqual(
            set(first.keys()),
            {"recording_id", "title", "created_at", "speaker", "start_seconds", "end_seconds", "passage"},
        )
        self.assertEqual(first["title"], "Q4 Launch Sync")
        self.assertEqual(first["created_at"], "2026-12-10T10:30:00Z")
        self.assertEqual(first["speaker"], "Mik")
        self.assertEqual(first["start_seconds"], 12.0)
        self.assertEqual(first["end_seconds"], 18.0)
        # Surrounding context includes previous and next segments
        self.assertIn("Биллинг и деплой", first["passage"])
        self.assertIn("roadmap stays green", first["passage"])
        self.assertIn("Ο λόγος", first["passage"])

        # Russian / Cyrillic case-insensitive search (including uppercase query)
        ru_res = self._call_search({"query": "БИЛЛИНГ"})
        self.assertFalse(ru_res["isError"])
        ru_data = ru_res["structuredContent"]
        self.assertEqual(ru_data["count"], 2)
        self.assertEqual([m["recording_id"] for m in ru_data["matches"]], [self.rec_newest, self.rec_middle])
        self.assertEqual(ru_data["matches"][0]["speaker"], "Анна")

        # Greek case-insensitive search including final sigma folding (ΛΌΓΟΣ -> λόγος)
        el_res = self._call_search({"query": "ΛΌΓΟΣ"}, framing="lsp")
        self.assertFalse(el_res["isError"])
        el_data = el_res["structuredContent"]
        self.assertEqual(el_data["count"], 1)
        self.assertEqual(el_data["matches"][0]["recording_id"], self.rec_newest)
        self.assertEqual(el_data["matches"][0]["start_seconds"], 25.0)
        self.assertEqual(el_data["matches"][0]["end_seconds"], 30.5)

    def test_speaker_filter_handles_you_them_others_and_named_substrings(self) -> None:
        # "You" matches microphone channel (both named SPEAKER_00 on microphone and unnamed microphone)
        you_res = self._call_search({"query": "roadmap", "speaker": "You"})["structuredContent"]
        self.assertEqual(
            [(m["recording_id"], m["speaker"], m["start_seconds"]) for m in you_res["matches"]],
            [
                (self.rec_newest, "Mik", 12.0),
                (self.rec_newest, "You", 40.0),
            ],
        )

        # "Them" normalizes to system audio participants ("Others" and named system speakers)
        them_res = self._call_search({"query": "roadmap", "speaker": "Them"})["structuredContent"]
        self.assertEqual(
            [(m["recording_id"], m["speaker"]) for m in them_res["matches"]],
            [
                (self.rec_middle, "Others"),
                (self.rec_oldest, "Alex"),
            ],
        )

        # Named speaker substring (case-insensitive English and Cyrillic)
        alex_res = self._call_search({"query": "roadmap", "speaker": "al"})["structuredContent"]
        self.assertEqual(alex_res["count"], 1)
        self.assertEqual(alex_res["matches"][0]["speaker"], "Alex")

        anna_res = self._call_search({"query": "биллинг", "speaker": "анн"})["structuredContent"]
        self.assertEqual(anna_res["count"], 1)
        self.assertEqual(anna_res["matches"][0]["speaker"], "Анна")

        # Non-matching speaker yields zero results
        nobody_res = self._call_search({"query": "roadmap", "speaker": "Nonexistent"})["structuredContent"]
        self.assertEqual(nobody_res["count"], 0)
        self.assertEqual(nobody_res["matches"], [])

    def test_date_range_filtering_and_validation(self) -> None:
        # Inclusive date_from and date_to selecting only the middle recording (2026-12-08)
        mid = self._call_search({"query": "roadmap", "date_from": "2026-12-08", "date_to": "2026-12-08"})["structuredContent"]
        self.assertEqual([m["recording_id"] for m in mid["matches"]], [self.rec_middle])

        # date_from only excludes 2026-12-01
        after = self._call_search({"query": "roadmap", "date_from": "2026-12-05"})["structuredContent"]
        self.assertEqual(
            [m["recording_id"] for m in after["matches"]],
            [self.rec_newest, self.rec_newest, self.rec_middle],
        )

        # date_to only excludes 2026-12-10
        before = self._call_search({"query": "roadmap", "date_to": "2026-12-08"})["structuredContent"]
        self.assertEqual([m["recording_id"] for m in before["matches"]], [self.rec_middle, self.rec_oldest])

        # Invalid ISO date returns MCP tool error
        bad_date = self._call_search({"query": "roadmap", "date_from": "12/10/2026"})
        self.assertTrue(bad_date["isError"])
        self.assertIn("YYYY-MM-DD", bad_date["content"][0]["text"])

        # Empty query returns MCP tool error
        empty_q = self._call_search({"query": "   "})
        self.assertTrue(empty_q["isError"])
        self.assertIn("non-empty", empty_q["content"][0]["text"])

    def test_limit_multi_token_ranking_and_malformed_recordings(self) -> None:
        # Limit slices top matches while reporting total_matches
        limited = self._call_search({"query": "roadmap", "limit": 2})["structuredContent"]
        self.assertEqual(limited["count"], 2)
        self.assertEqual(limited["total_matches"], 4)

        # Multi-word non-adjacent match works and malformed timing falls back cleanly to 0.0
        fallback = self._call_search({"query": "fallback check"})["structuredContent"]
        self.assertEqual(fallback["count"], 1)
        self.assertEqual(fallback["matches"][0]["recording_id"], "88888888-malformed-rows")
        self.assertEqual(fallback["matches"][0]["start_seconds"], 0.0)
        self.assertEqual(fallback["matches"][0]["end_seconds"], 0.0)

        # Non-existent recordings root returns empty cleanly
        missing_env = dict(self.env)
        missing_env["OPENRAMBLE_RECORDINGS_ROOT"] = str(self.root / "does-not-exist")
        responses = rpc_session(
            [{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "search_meetings", "arguments": {"query": "roadmap"}}}],
            missing_env,
        )
        res = responses[0]["result"]["structuredContent"]
        self.assertEqual(res["count"], 0)
        self.assertEqual(res["recordings_scanned"], 0)
        self.assertEqual(res["matches"], [])

    def test_cross_platform_default_recordings_roots(self) -> None:
        mcp = load_mcp_module()

        mac_root = mcp.recordings_root(platform="darwin", env={})
        self.assertEqual(mac_root, Path("~/Library/Application Support/OpenRamble/Recordings").expanduser())

        win_local = mcp.recordings_root(platform="win32", env={"LOCALAPPDATA": "/tmp/win-local"})
        self.assertEqual(win_local, Path("/tmp/win-local/OpenRamble/Recordings"))

        win_fallback = mcp.recordings_root(platform="win32", env={})
        self.assertEqual(win_fallback, Path("~/AppData/Local/OpenRamble/Recordings").expanduser())

        linux_xdg = mcp.recordings_root(platform="linux", env={"XDG_DATA_HOME": "/tmp/xdg-data"})
        self.assertEqual(linux_xdg, Path("/tmp/xdg-data/openramble/Recordings"))

        linux_fallback = mcp.recordings_root(platform="linux", env={})
        self.assertEqual(linux_fallback, Path("~/.local/share/openramble/Recordings").expanduser())

        explicit = mcp.recordings_root(platform="linux", env={"OPENRAMBLE_RECORDINGS_ROOT": "/tmp/custom-recs"})
        self.assertEqual(explicit, Path("/tmp/custom-recs"))

        support_override = mcp.recordings_root(platform="linux", env={"OPENRAMBLE_SUPPORT_ROOT": "/tmp/custom-support"})
        self.assertEqual(support_override, Path("/tmp/custom-support/OpenRamble/Recordings"))


class UnifiedSearchAndListenTests(unittest.TestCase):
    def test_search_combines_dictations_and_meetings_offline(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            hist_dir = root / "OpenRamble" / "History"
            hist_dir.mkdir(parents=True)
            (hist_dir / "history.json").write_text(
                json.dumps(
                    [
                        {
                            "id": "aaaaaaaa-1111-2222-3333-444444444444",
                            "date": 818586000.0,
                            "text": "Ship bauspiel keyboard style pill",
                            "appName": "Cursor",
                            "durationSeconds": 2.4,
                            "isKept": False,
                        }
                    ]
                ),
                encoding="utf-8",
            )
            rec_id = "bbbbbbbb-1111-2222-3333-444444444444"
            rec_dir = root / "OpenRamble" / "Recordings" / rec_id
            rec_dir.mkdir(parents=True)
            (rec_dir / "meta.json").write_text(
                json.dumps(
                    {
                        "id": rec_id,
                        "title": "Design Review",
                        "startedAt": "2026-12-20T12:00:00Z",
                        "duration": 60.0,
                        "transcriptionState": "complete",
                        "isMeeting": True,
                        "speakerNames": {"SPEAKER_00": "Mik"},
                    }
                ),
                encoding="utf-8",
            )
            (rec_dir / "transcript.json").write_text(
                json.dumps(
                    {
                        "utterances": [
                            {"start": 5.0, "end": 8.0, "speakerID": "SPEAKER_00", "text": "Keep bauspiel clean and minimal."}
                        ]
                    }
                ),
                encoding="utf-8",
            )

            env = dict(os.environ)
            env["OPENRAMBLE_SUPPORT_ROOT"] = str(root)
            responses = rpc_session(
                [{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "search", "arguments": {"query": "bauspiel", "limit": 10}}}],
                env,
            )
            res = responses[0]["result"]
            self.assertFalse(res["isError"])
            payload = res["structuredContent"]
            self.assertEqual(payload["count"], 2)
            kinds = {item["kind"] for item in payload["results"]}
            self.assertEqual(kinds, {"dictation", "meeting"})

    def test_listen_invokes_local_cli_and_returns_spoken_text(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cli = Path(tmp) / "fake-openramble"
            cli.write_text(
                "#!/usr/bin/env python3\n"
                "import json, sys\n"
                "assert sys.argv[1:] == ['listen', '--json', '--timeout', '15'], sys.argv\n"
                "print(json.dumps({'id': '123', 'text': 'ship the green branch', 'timestamp': '2026-12-21T19:00:00Z', 'durationSeconds': 1.8}))\n",
                encoding="utf-8",
            )
            os.chmod(cli, 0o755)
            env = dict(os.environ)
            env["OPENRAMBLE_CLI"] = str(cli)

            responses = rpc_session(
                [{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "listen", "arguments": {"timeout_seconds": 15}}}],
                env,
            )
            res = responses[0]["result"]
            self.assertFalse(res["isError"])
            self.assertEqual(res["structuredContent"]["text"], "ship the green branch")
            self.assertEqual(res["structuredContent"]["durationSeconds"], 1.8)

    def test_listen_surfaces_cli_error_without_swallowing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            cli = Path(tmp) / "fake-openramble"
            cli.write_text(
                "#!/usr/bin/env python3\n"
                "import sys\n"
                "print('OpenRamble is not running.', file=sys.stderr)\n"
                "sys.exit(69)\n",
                encoding="utf-8",
            )
            os.chmod(cli, 0o755)
            env = dict(os.environ)
            env["OPENRAMBLE_CLI"] = str(cli)

            responses = rpc_session(
                [{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "listen", "arguments": {}}}],
                env,
            )
            res = responses[0]["result"]
            self.assertTrue(res["isError"])
            self.assertIn("not running", res["content"][0]["text"])


if __name__ == "__main__":
    unittest.main()
