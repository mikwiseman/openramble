#!/usr/bin/env python3
"""Serves the listening page to this Mac only and writes down what each app typed.

    python3 -B serve.py ROUND        then open the address that it prints

ROUND is a folder made by prepare.py. The answers go to ROUND/answers/<app>.jsonl,
one line for each try, and nothing is ever rewritten. Nothing leaves the Mac: the
page may only talk to this program.
"""
import datetime
import json
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
FONTS = HERE.parents[1] / "apps/desktop/ui"   # the letters of the app itself
AGAIN = 10  # RULE.md: so many sentences may be played once more for each app
# What has to be so before an app may listen. Each line gets a tick, and the ticked lines
# are what is written down. The names are from the makers' own pages, read on 30 and 31
# December 2026. No app was opened for this, so look whether they are still called so.
APPS = {
    "wispr-flow": ("Wispr Flow", ["Data and Privacy: “Improve the model for everyone” off, “Dictation cloud storage” off. Look again after every sign-in", "“Context Awareness”: leave it, and write below how it stands", "“Mute music while dictating” off", "Language: English", "Updates: not in the middle of the round"]),
    "typeless": ("Typeless", ["“Cloud Sync” off, “Keep history” on Never", "What it calls product improvement: off. If there is no such switch, it hears nothing", "Audio: “Mute when dictating” off", "Language: English", "Updates: not in the middle of the round"]),
    "superwhisper": ("Superwhisper", ["Its data agreement is in our hands and rules out storing at the maker and training. No switch was found for either, so without it the app hears nothing", "Application: “Error logging” off", "It keeps copies in ~/superwhisper/recordings on this Mac, and no switch was found for that: I delete them after the last take", "Language: English", "Updates: not in the middle of the round"]),
    "apple-dictation": ("Apple Dictation", ["System Settings, Keyboard, Dictation: on, language English. Its text there has to say that the Mac does it by itself", "Privacy & Security, Analytics & Improvements: “Improve Siri & Dictation” off", "Its version is the version of macOS"]),
}
KINDS = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8",
         ".css": "text/css; charset=utf-8", ".woff2": "font/woff2", ".wav": "audio/wav"}
POLICY = ("default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; "
          "connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'")
# "played" is written when a take begins, and then how it went.
STATES = ("played", "ok", "empty", "broken", "out")
FIELDS = {"app", "version", "setup", "take", "text", "status", "why", "late", "heard_db"}


def rows_of(folder: Path, app: str) -> list:
    path = folder / "answers" / f"{app}.jsonl"
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()] if path.exists() else []


def again(rows: list) -> int:
    """How often something was played once more, also when the window was closed in the middle."""
    played = [row["take"] for row in rows if row["status"] == "played"]
    return len(played) - len(set(played))


def state(folder: Path, app: str) -> dict:
    """How far an app is, without a word of what it wrote."""
    rows = rows_of(folder, app)
    last = rows[-1] if rows else {"version": "", "setup": ""}
    # A text that was kept and then found doubtful is heard once more.
    ends = {row["take"]: row["status"] for row in rows if row["status"] in ("ok", "empty", "broken")}
    return {"app": app, "name": APPS[app][0], "before": APPS[app][1], "version": last["version"], "setup": last["setup"],
            "heard": sorted(take for take, how in ends.items() if how != "broken"),
            "played": sorted({row["take"] for row in rows if row["status"] == "played"}), "again": again(rows),
            "out": next((row["why"] for row in rows if row["status"] == "out"), "")}


def handler(folder: Path):
    made = json.loads((folder / "takes.json").read_text(encoding="utf-8"))
    # The page never gets the sentences: whoever sits there shouldn't judge.
    listing = [{key: take[key] for key in ("take", "person", "kind", "seconds", "sound")} for take in made["takes"]]
    known, sounds = {take["take"] for take in listing if take["kind"] != "practice"}, {take["sound"] for take in listing}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def reply(self, code: int, kind: str, body: bytes) -> None:
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Content-Security-Policy", POLICY)
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)

        def ours(self) -> bool:
            """Another site open in the same browser gets nothing."""
            port = self.server.server_address[1]
            here = {f"127.0.0.1:{port}", f"localhost:{port}"}
            origin = self.headers.get("Origin")
            return self.headers.get("Host") in here and (origin is None or origin.split("//")[-1] in here)

        def do_GET(self):
            path = self.path[1:].split("?")[0]
            if not self.ours():
                return self.reply(403, "text/plain", b"no")
            if path == "round":
                body = {"rehearsal": made["rehearsal"], "again": AGAIN, "takes": listing, "apps": [state(folder, app) for app in APPS]}
                return self.reply(200, "application/json", json.dumps(body).encode())
            if path in sounds:
                return self.reply(200, "audio/wav", (folder / path).read_bytes())
            name = path or "page.html"
            if re.fullmatch(r"page\.(html|js|css)|tap\.js|fonts/[\w-]+\.woff2", name):
                return self.reply(200, KINDS[Path(name).suffix], ((FONTS if name.startswith("fonts/") else HERE) / name).read_bytes())
            self.reply(404, "text/plain", b"not here")

        def do_POST(self):
            size = int(self.headers.get("Content-Length") or 0)
            if self.path != "/answer" or not self.ours() or not 0 < size < 1_000_000:
                return self.reply(403, "text/plain", b"no")
            row = json.loads(self.rfile.read(size))
            if set(row) != FIELDS or row["app"] not in APPS or row["status"] not in STATES:
                return self.reply(400, "text/plain", b"this is no answer")
            # An app is left out before it hears anything, or not at all.
            now = state(folder, row["app"])
            if now["out"] or (rows_of(folder, row["app"]) if row["status"] == "out" else row["take"] not in known):
                return self.reply(400, "text/plain", b"this can't be written any more")
            if row["status"] == "played" and row["take"] in now["played"] and now["again"] >= AGAIN:
                return self.reply(400, "text/plain", b"nothing may be played once more")
            row["at"] = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
            (folder / "answers").mkdir(exist_ok=True)
            with open(folder / "answers" / f"{row['app']}.jsonl", "a", encoding="utf-8") as out:
                out.write(json.dumps(row, ensure_ascii=False) + "\n")
            self.reply(200, "application/json", b"{}")

    return Handler


def server(folder: Path, port: int = 8771) -> ThreadingHTTPServer:
    return ThreadingHTTPServer(("127.0.0.1", port), handler(folder))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    running = server(Path(sys.argv[1]).expanduser().resolve())
    print(f"Open http://127.0.0.1:{running.server_address[1]} in Chrome. Control-C ends it.")
    try:
        running.serve_forever()
    except KeyboardInterrupt:
        print()
