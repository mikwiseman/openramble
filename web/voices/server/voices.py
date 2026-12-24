#!/usr/bin/env python3
"""The mailbox of the recording app: it takes signed consents and recordings.

    voices.py serve FOLDER [--port 8787] [--free 10] [--pages DIST]
    voices.py invite FOLDER ADDRESS        a new personal link, printed once
    voices.py list FOLDER                  numbers, minutes, who withdrew

One file, Python 3.11 or newer, nothing to install. It listens on this
computer only, and a web server with https stands in front of it. It calls
nobody. What lies in FOLDER:

    people/017.json            when invited, and the SHA-256 of the person's code
    signed/017.json            name, both documents as they were signed, signature
    recordings/017/ID.wav      one recording as the microphone gave it
    recordings/017/ID.json     what was read, language, device, loudness, noise

A person is a number. The name stands only in signed/. Whoever has the code of
a link can add recordings under its number, and take all of them back. Nothing
is ever written over. The log holds numbers and sizes and nothing else.
"""

import argparse
import hashlib
import json
import os
import re
import secrets
import shutil
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ID = re.compile(r"^/api/takes/([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\.(wav|json)$")
LARGEST = {"wav": 80 << 20, "json": 64 << 10, "signed": 1 << 20}
"""Five minutes at 48,000 samples a second are 29 MB."""
MOST = 8 << 30
"""One link can't fill the disk: this is 24 hours of speech."""


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


class Mailbox:
    def __init__(self, folder, free=10):
        self.folder = Path(folder)
        self.free = free * (1 << 30)
        self.lock = threading.Lock()
        for name in ("people", "signed", "recordings"):
            (self.folder / name).mkdir(mode=0o700, parents=True, exist_ok=True)

    def invite(self):
        """A new number and its code. The code is not kept, only its sum."""
        with self.lock:
            number = f"{max((int(one.stem) for one in (self.folder / 'people').glob('*.json')), default=0) + 1:03d}"
            code = secrets.token_urlsafe(18)
            self.put(self.folder / "people" / f"{number}.json", {"invited": now(), "code": hashlib.sha256(code.encode()).hexdigest()})
        return number, code

    def who(self, code):
        """The number that belongs to a code, or None."""
        given = hashlib.sha256(code.encode()).hexdigest()
        found = None
        for one in (self.folder / "people").glob("*.json"):
            if secrets.compare_digest(json.loads(one.read_text())["code"], given):
                found = one.stem
        return found

    def put(self, path, value):
        """Writes a small file so that it is there whole or not at all."""
        with tempfile.NamedTemporaryFile("w", dir=path.parent, prefix=".", delete=False, encoding="utf-8") as file:
            json.dump(value, file, ensure_ascii=False, indent=1)
            file.flush()
            os.fsync(file.fileno())
        os.replace(file.name, path)

    def signed(self, number):
        """What a person signed, as long as they have not withdrawn it."""
        path = self.folder / "signed" / f"{number}.json"
        if not path.exists():
            return None
        papers = json.loads(path.read_text(encoding="utf-8"))
        return papers[-1]["signed"] if "withdrawn" not in papers[-1] else None

    def sign(self, number, signed):
        with self.lock:
            if self.signed(number):
                return
            path = self.folder / "signed" / f"{number}.json"
            papers = json.loads(path.read_text(encoding="utf-8")) if path.exists() else []
            self.put(path, [*papers, {"received": now(), "signed": signed}])

    def takes(self, number):
        for one in sorted((self.folder / "recordings" / number).glob("*.json")):
            yield json.loads(one.read_text(encoding="utf-8"))

    def size(self, number):
        return sum(one.stat().st_size for one in (self.folder / "recordings" / number).glob("*"))

    def is_full(self, more):
        return shutil.disk_usage(self.folder).free - more < self.free

    def withdraw(self, number):
        """Deletes every recording. The papers stay, with the day they ended."""
        with self.lock:
            shutil.rmtree(self.folder / "recordings" / number, ignore_errors=True)
            if self.signed(number):
                path = self.folder / "signed" / f"{number}.json"
                papers = json.loads(path.read_text(encoding="utf-8"))
                papers[-1]["withdrawn"] = now()
                self.put(path, papers)


class Refused(Exception):
    def __init__(self, status):
        super().__init__(status)
        self.status = status


class Caller(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 60
    mailbox: Mailbox
    pages: Path | None = None

    def number(self):
        kind, _, code = self.headers.get("Authorization", "").partition(" ")
        number = self.mailbox.who(code) if kind == "Bearer" and code else None
        if not number:
            raise Refused(401)
        return number

    def length(self, kind):
        try:
            length = int(self.headers["Content-Length"])
        except (TypeError, ValueError):
            raise Refused(411) from None
        if not 0 < length <= LARGEST[kind]:
            raise Refused(413)
        return length

    def small(self, kind):
        try:
            value = json.loads(self.rfile.read(self.length(kind)))
        except ValueError:
            raise Refused(400) from None
        if not isinstance(value, dict):
            raise Refused(400)
        return value

    def answer(self, value, status=200):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def sound(self, number, take):
        """Takes a recording as it comes, and gives its sum."""
        length = self.length("wav")
        folder = self.mailbox.folder / "recordings" / number
        folder.mkdir(mode=0o700, exist_ok=True)
        if self.mailbox.is_full(length) or self.mailbox.size(number) + length > MOST:
            raise Refused(507)
        summed = hashlib.sha256()
        with tempfile.NamedTemporaryFile(dir=folder, prefix=".", delete=False) as file:
            try:
                left = length
                while left:
                    part = self.rfile.read(min(left, 1 << 16))
                    if not part:
                        raise Refused(400)
                    file.write(part)
                    summed.update(part)
                    left -= len(part)
                file.flush()
                os.fsync(file.fileno())
                try:
                    os.link(file.name, folder / f"{take}.wav")
                except FileExistsError:
                    # The app sends again what it doesn't know has arrived.
                    if hashlib.sha256((folder / f"{take}.wav").read_bytes()).digest() != summed.digest():
                        raise Refused(409) from None
            finally:
                os.unlink(file.name)
        return {"sha256": summed.hexdigest()}

    def about(self, number, take):
        """What a recording is. It is only taken when its sound is here."""
        value = self.small("json")
        folder = self.mailbox.folder / "recordings" / number
        path = folder / f"{take}.json"
        if not (folder / f"{take}.wav").exists():
            raise Refused(409)
        if not path.exists():
            self.mailbox.put(path, {**value, "id": take, "person": number, "received": now()})
        return {"kept": True}

    def handle_one(self, method):
        try:
            if not self.path.startswith("/api/"):
                if method != "GET" or not self.pages:
                    raise Refused(404)
                return self.page()
            number = self.number()
            if self.path == "/api/me" and method == "GET":
                known = [{name: take.get(name) for name in ("id", "name", "part", "seconds")} for take in self.mailbox.takes(number)]
                return self.answer({"number": number, "signed": self.mailbox.signed(number), "takes": known})
            if self.path == "/api/me" and method == "DELETE":
                self.mailbox.withdraw(number)
                self.note(number, "withdrew")
                return self.answer({"deleted": True})
            if self.path == "/api/signed" and method == "PUT":
                self.mailbox.sign(number, self.small("signed"))
                self.note(number, "signed")
                return self.answer({"signed": True})
            found = ID.match(self.path)
            if not found or method != "PUT":
                raise Refused(404)
            if not self.mailbox.signed(number):
                raise Refused(403)
            take, kind = found.groups()
            self.answer(self.sound(number, take) if kind == "wav" else self.about(number, take))
            if kind == "wav":
                self.note(number, f"{self.headers['Content-Length']} bytes")
        except Refused as refused:
            self.refuse(refused.status)
        except (ConnectionError, TimeoutError):
            self.close_connection = True

    def refuse(self, status):
        """Says no. What was not read would be taken for the next question, so the line ends."""
        self.close_connection = True
        self.send_response(status)
        self.send_header("Connection", "close")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def page(self):
        """The app's own files, for trying it without a web server."""
        path = (self.pages / self.path.split("?")[0].lstrip("/")).resolve()
        if path.is_dir():
            path /= "index.html"
        if not path.is_relative_to(self.pages) or not path.is_file():
            raise Refused(404)
        kinds = {".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".json": "application/json", ".svg": "image/svg+xml", ".woff2": "font/woff2", ".mp3": "audio/mpeg"}
        body = path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", kinds.get(path.suffix, "application/octet-stream"))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.handle_one("GET")

    def do_PUT(self):
        self.handle_one("PUT")

    def do_DELETE(self):
        self.handle_one("DELETE")

    def note(self, number, what):
        print(now(), number, what, flush=True)

    def log_message(self, *_):
        """The visitor's address is nobody's business."""


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        """A line that broke is no news. Anything else is, without the address."""
        error = sys.exception()
        if not isinstance(error, OSError):
            print(now(), "error", type(error).__name__, flush=True)


def serve(folder, port=8787, free=10, pages=None):
    handler = type("Here", (Caller,), {"mailbox": Mailbox(folder, free), "pages": Path(pages).resolve() if pages else None})
    return Server(("127.0.0.1", port), handler)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    does = parser.add_subparsers(dest="does", required=True)
    one = does.add_parser("serve")
    one.add_argument("folder")
    one.add_argument("--port", type=int, default=8787)
    one.add_argument("--free", type=float, default=10, help="GB of the disk that stay free")
    one.add_argument("--pages")
    one = does.add_parser("invite")
    one.add_argument("folder")
    one.add_argument("address")
    one = does.add_parser("list")
    one.add_argument("folder")
    given = parser.parse_args()
    os.umask(0o077)
    if given.does == "serve":
        server = serve(given.folder, given.port, given.free, given.pages)
        print(f"listening on 127.0.0.1:{server.server_address[1]}", flush=True)
        server.serve_forever()
    elif given.does == "invite":
        number, code = Mailbox(given.folder).invite()
        print(f"{number}  {given.address.rstrip('/')}/#{code}")
    else:
        mailbox = Mailbox(given.folder)
        for path in sorted((mailbox.folder / "people").glob("*.json")):
            takes = list(mailbox.takes(path.stem))
            state = "signed" if mailbox.signed(path.stem) else "not signed"
            print(f"{path.stem}  {state}  {len(takes)} recordings  {sum(take.get('seconds') or 0 for take in takes) / 60:.1f} minutes")


if __name__ == "__main__":
    sys.exit(main())
