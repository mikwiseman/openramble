#!/usr/bin/env python3
"""Label six silent pictures at a time. Only the labels go to disk.

    python3 label.py NAME
    python3 label.py --agree A B

Use --folder DIR instead of ~/Ramble Talks for a try.
"""

import argparse
import base64
import fcntl
import hashlib
import json
import os
import re
import subprocess
import tempfile
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


def pieces(folder):
    """Full five-second intervals of speech and one interval per face sentence."""
    for path in (folder / "recordings").glob("*/*.json"):
        film = path.with_suffix(".mp4")
        if not film.is_file():
            continue
        take = json.loads(path.read_text(encoding="utf-8"))
        talk = take["kind"] == "talk"
        duration = take["film"]["seconds"]
        for at in range(0, int(take["seconds"] // 5) * 5 if talk else 1, 5):
            key = f"{path.parent.name}\t{path.stem}\t{at}"
            yield key, (film, at, min(5, duration - at) if talk else duration, take["tone"] if talk else None)


def strip(film, at, seconds, tone):
    # Sample near the centre of each sixth. Repeat the last frame if the camera
    # stopped a fraction early. Only a JPEG goes down the pipe, never the film.
    filters = f"tpad=stop_mode=clone:stop_duration=1,fps=6/{seconds:.6f},scale=640:480,tile=3x2"
    made = subprocess.run([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-protocol_whitelist", "file", "-f", "mov",
        "-ss", str(at), "-i", str(film), "-an", "-vf", filters, "-frames:v", "1",
        "-c:v", "mjpeg", "-q:v", "3", "-f", "image2pipe", "pipe:1",
    ], check=True, capture_output=True, timeout=20)
    if not made.stdout:
        raise ValueError("no pictures")
    return base64.b64encode(made.stdout).decode("ascii")


def fingerprint(key):
    return hashlib.sha256(key.encode()).hexdigest()


def labels(path):
    if not path.exists():
        return {}
    return dict(row.rsplit("\t", 1) for row in path.read_text(encoding="utf-8").splitlines())


class Session:
    def __init__(self, folder, name):
        self.path = folder / "labels" / f"{name}.tsv"
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.all = dict(sorted(pieces(folder), key=lambda one: fingerprint(one[0])))

    def next_piece(self, done):
        # A withdrawal may have arrived while the page was open.
        for key in list(self.all):
            if key not in done:
                if self.all[key][0].is_file():
                    return key
                del self.all[key]
        return None

    def show(self):
        done = labels(self.path)
        key = self.next_piece(done)
        current = {"index": len(done.keys() & self.all.keys()), "total": len(self.all)}
        if key:
            current.update(key=fingerprint(key), image=strip(*self.all[key]))
        return current

    def mark(self, action):
        # voices.py forget takes the same lock after removing the films. Never
        # put a row back from an old page or write a key for the wrong strip.
        lock = os.open(self.path.parent, os.O_RDONLY)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX)
            done = labels(self.path)
            if action == "back":
                if not done:
                    return True
                done.popitem()
            else:
                key = self.next_piece(done)
                sent, _, value = action.partition("/")
                if not key or sent != fingerprint(key) or value not in ("1", "2", "3", "4"):
                    return False
                done[key] = value
            with tempfile.NamedTemporaryFile("w", dir=self.path.parent, encoding="utf-8", delete=False) as out:
                for key, value in done.items():
                    out.write(f"{key}\t{value}\n")
                out.flush()
                os.fsync(out.fileno())
            os.replace(out.name, self.path)
            return True
        finally:
            os.close(lock)


def count(yes, total):
    return f"{yes} of {total} ({100 * yes / total:.1f} of 100)" if total else "no labels"


def agree(folder, a, b):
    tones = {key: piece[-1] for key, piece in pieces(folder)}
    first, second = [labels(folder / "labels" / f"{name}.tsv") for name in (a, b)]
    both = first.keys() & second.keys() & tones.keys()
    print("Agreement", count(sum(first[k] == second[k] for k in both), len(both)))
    for name, answers in ((a, first), (b, second)):
        for tone in ("light", "plain"):
            values = [v for k, v in answers.items() if tones.get(k) == tone]
            print(name, tone, "clear smile", count(values.count("1"), len(values)))


HTML = """<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Talk Round</title>
<style>
  :root { color-scheme: light dark; font: 17px system-ui; }
  body { margin: 0; min-height: 100vh; display: grid; align-content: center; gap: 2rem; text-align: center; }
  img { display: block; width: min(100%, calc((100vh - 190px) * 2)); margin-inline: auto; aspect-ratio: 2; }
  nav { display: flex; flex-wrap: wrap; justify-content: center; gap: .6rem; }
  button { font: inherit; padding: .7em 1em; border-radius: 2em; border: 1px solid GrayText; background: transparent; }
  button:enabled:hover, button:focus-visible { color: Canvas; background: CanvasText; cursor: pointer; }
  kbd { font: bold 1em system-ui; margin-right: .4em; }
</style>
<div role="status"></div>
<img alt="Six frames in time order">
<nav>
  <button data-key="1"><kbd>1</kbd> Clear smile</button>
  <button data-key="2"><kbd>2</kbd> Faint or short</button>
  <button data-key="3"><kbd>3</kbd> No smile</button>
  <button data-key="4"><kbd>4</kbd> Can’t tell</button>
  <button data-key="Backspace"><kbd>⌫</kbd> Back</button>
</nav>
<script>
const picture = document.querySelector("img");
const progress = document.querySelector("[role=status]");
const buttons = [...document.querySelectorAll("button")];
let current, busy = false;
async function show(key) {
  if (busy) return;
  busy = true;
  buttons.forEach(b => b.disabled = true);
  try {
    if (key) {
      const path = key === "Backspace" ? "back" : current.key + "/" + key;
      const saved = await fetch(path, { method: "POST" });
      if (!saved.ok && saved.status !== 409) throw Error();
    }
    picture.style.visibility = "hidden";
    picture.removeAttribute("src");
    progress.textContent = "One moment…";
    const response = await fetch("piece");
    if (!response.ok) throw Error();
    current = await response.json();
    if (current.image) {
      picture.src = "data:image/jpeg;base64," + current.image;
      await picture.decode();
      picture.style.visibility = "visible";
      progress.textContent = (current.index + 1) + " of " + current.total;
    } else progress.textContent = "Done · " + current.total + " saved";
    buttons.forEach(b => b.disabled = b.dataset.key === "Backspace" ? !current.index : !current.key);
    busy = false;
  } catch {
    progress.textContent = "Couldn’t load or save. Check the local app and reload this page.";
  }
}
buttons.forEach(b => b.onclick = () => show(b.dataset.key));
document.addEventListener("keydown", e => {
  const button = buttons.find(b => b.dataset.key === e.key);
  if (!button || e.metaKey || e.ctrlKey || e.altKey) return;
  e.preventDefault();
  if (!e.repeat) button.click();
});
show();
</script></html>"""


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, status, body=b"", kind="text/plain"):
        self.send_response(status)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'; img-src data:; "
                         "script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        host = f"127.0.0.1:{self.server.server_port}"
        if self.headers.get("Host") != host:
            return self.send(403)
        if self.command == "POST":
            if self.headers.get("Origin") != f"http://{host}":
                return self.send(403)
            return self.send(204 if self.server.session.mark(self.path[1:]) else 409)
        if self.path == "/":
            return self.send(200, HTML.encode(), "text/html; charset=utf-8")
        if self.path == "/piece":
            try:
                return self.send(200, json.dumps(self.server.session.show()).encode(), "application/json")
            except (ValueError, OSError, subprocess.SubprocessError):
                return self.send(500)
        return self.send(404)

    do_POST = do_GET


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--folder", type=Path, default=Path.home() / "Ramble Talks")
    parser.add_argument("--agree", nargs=2, metavar=("A", "B"))
    parser.add_argument("name", nargs="?")
    args = parser.parse_args()
    names = args.agree or [args.name]
    if bool(args.agree) == bool(args.name) or any(not re.fullmatch(r"[\w-]+", name) for name in names):
        parser.error("give NAME or --agree A B, using letters, numbers, underscores or dashes")
    if args.agree:
        return agree(args.folder, *args.agree)
    session = Session(args.folder, args.name)
    with HTTPServer(("127.0.0.1", 0), Page) as server:
        server.session = session
        print(f"http://127.0.0.1:{server.server_port}/", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
