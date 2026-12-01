#!/usr/bin/env python3
"""One page for listening to labelled clips, one clip at a time, and the answers saved on this Mac.

    python3 label/review.py build --set Russian=DIR --set English=DIR --out FOLDER [--kept 15] [--dropped 8] [--seed 1]
    python3 label/review.py serve --dir FOLDER [--port 8824]
    python3 label/review.py result --dir FOLDER

build   DIR holds train.jsonl (the clips the label rule kept, with the label) and dropped.jsonl
        (the clips it dropped, with both models' texts), as merge_ru.py and label_en.py write
        them. It picks clips of 4 to 20 seconds with a fixed seed, so two people hear the same
        sample, and writes FOLDER/listen.html: one file, with the audio inside it as AAC made by
        macOS's afconvert.
serve   serves FOLDER on this Mac only (127.0.0.1) and keeps the answers in FOLDER/marks.json:
        the page reads them when it opens and sends them after every answer. Opened without
        this server, the page keeps the answers in the browser.
result  prints the counts from FOLDER/marks.json.

The page shows one clip, plays it, and asks one question with one key per answer:
    a kept clip      the label is right, wrong, or cannot be told
    a dropped clip   the first text is right, the second, both, neither, or cannot be told
The words where the two texts of a dropped clip differ are marked.

Numbers cannot show a label that is wrong in a way both models share. Listening can.
"""
from __future__ import annotations

import argparse
import base64
import collections
import http.server
import json
import random
import subprocess
import tempfile
import threading
import wave
from pathlib import Path

PAGE = r"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Listen to the labels</title>
<style>
:root { --ink: #1b1b1a; --soft: #77756e; --line: #e4e1d8; --page: #fbfaf7; --card: #ffffff; --mark: #fff0b8; --pick: #1b1b1a; --pick-ink: #fbfaf7; --bar: #1b1b1a; }
@media (prefers-color-scheme: dark) { :root { --ink: #eceae4; --soft: #9a988f; --line: #33322e; --page: #161614; --card: #1e1e1b; --mark: #5a4a12; --pick: #eceae4; --pick-ink: #161614; --bar: #eceae4; } }
* { box-sizing: border-box; }
html, body { height: 100%; }
body { background: var(--page); color: var(--ink); font: 17px/1.55 -apple-system, system-ui, sans-serif; margin: 0; }
main { max-width: 760px; margin: 0 auto; padding: 28px 20px 40px; min-height: 100%; display: flex; flex-direction: column; }
#bar { height: 3px; background: var(--line); border-radius: 2px; overflow: hidden; }
#bar i { display: block; height: 100%; width: 0; background: var(--bar); transition: width .25s ease; }
#top { display: flex; justify-content: space-between; align-items: baseline; color: var(--soft); font-size: 14px; margin: 14px 0 0; }
#stage { flex: 1; display: flex; flex-direction: column; justify-content: flex-start; padding: 9vh 0 20px; }
#stage.middle { justify-content: center; padding-top: 28px; }
h1 { font: 400 40px/1.15 "New York", "Iowan Old Style", Georgia, serif; margin: 0 0 16px; letter-spacing: -.01em; }
p { margin: 0 0 12px; max-width: 34em; }
p.soft { color: var(--soft); }
audio { width: 100%; height: 40px; margin: 0 0 26px; }
.who { color: var(--soft); font-size: 13px; letter-spacing: .02em; margin: 0 0 4px; }
.text { font: 400 25px/1.4 "New York", "Iowan Old Style", Georgia, serif; margin: 0 0 22px; overflow-wrap: anywhere; }
.text mark { background: var(--mark); color: inherit; border-radius: 4px; padding: 0 3px; margin: 0 -1px; }
.ask { color: var(--soft); font-size: 15px; margin: 8px 0 12px; }
.answers { display: flex; flex-wrap: wrap; gap: 10px; }
button { font: inherit; color: var(--ink); background: var(--card); border: 1px solid var(--line); border-radius: 14px; padding: 13px 18px 13px 14px;
  min-height: 54px; cursor: pointer; display: inline-flex; align-items: center; gap: 10px; transition: transform .08s ease, background .15s ease, border-color .15s ease; }
button:hover { border-color: var(--soft); }
button:active { transform: scale(.97); }
button.picked { background: var(--pick); color: var(--pick-ink); border-color: var(--pick); }
button kbd { font: 600 12px/1 ui-monospace, Menlo, monospace; color: var(--soft); border: 1px solid var(--line); border-radius: 6px; padding: 4px 6px; min-width: 22px; text-align: center; }
button.picked kbd { color: var(--pick-ink); border-color: transparent; opacity: .7; }
button.go { background: var(--pick); color: var(--pick-ink); border-color: var(--pick); padding: 13px 22px; }
#foot { color: var(--soft); font-size: 13px; display: flex; justify-content: space-between; gap: 16px; flex-wrap: wrap; }
#foot a { color: inherit; }
table { border-collapse: collapse; margin: 6px 0 22px; font-variant-numeric: tabular-nums; }
td, th { text-align: left; padding: 6px 22px 6px 0; border-bottom: 1px solid var(--line); font-weight: 400; }
th { color: var(--soft); font-size: 13px; }
@media (max-width: 520px) { h1 { font-size: 32px; } .text { font-size: 21px; } button { flex: 1 1 46%; } }
@media (prefers-reduced-motion: reduce) { * { transition: none !important; } }
</style></head><body><main>
<div id="bar"><i></i></div>
<div id="top"><span id="where"></span><span id="count"></span></div>
<div id="stage"></div>
<div id="foot"><span id="hint"></span><span id="saved"></span></div>
</main>
<script>
const CLIPS = __CLIPS__;
const ANSWERS = {
  kept: [["ok", "Correct"], ["wrong", "Wrong"], ["unsure", "Can't tell"]],
  dropped: [["first", "First is right"], ["second", "Second is right"], ["both", "Both are right"], ["neither", "Neither"], ["unsure", "Can't tell"]],
};
const KIND = { kept: "kept for training", dropped: "dropped" };
let marks = {}, at = -1, audio = null, server = false;
const $ = id => document.getElementById(id);
const esc = s => s.replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const plain = w => w.toLowerCase().replace(/ё/g, "е").replace(/[^\p{L}\p{N}]+/gu, "");

// The words of `a` that are not part of the longest run of words it shares with `b`, in order.
function differing(a, b) {
  const x = a.map(plain), y = b.map(plain), n = x.length, m = y.length;
  const t = Array.from({ length: n + 1 }, () => new Uint16Array(m + 1));
  for (let i = n - 1; i >= 0; i--) for (let j = m - 1; j >= 0; j--)
    t[i][j] = x[i] && x[i] === y[j] ? t[i + 1][j + 1] + 1 : Math.max(t[i + 1][j], t[i][j + 1]);
  const off = new Set();
  let i = 0, j = 0;
  while (i < n && j < m) {
    if (x[i] && x[i] === y[j]) { i++; j++; }
    else if (t[i + 1][j] >= t[i][j + 1]) { if (x[i]) off.add(i); i++; }
    else j++;
  }
  for (; i < n; i++) if (x[i]) off.add(i);
  return off;
}
const parts = text => text.split(/[\s\-\u2010-\u2015]+/).filter(Boolean);
function marked(text, other) {
  if (other === null) return esc(text);
  // A hyphen is not a difference: the parts of a word are compared, and the whole word is marked.
  const words = text.split(/\s+/).filter(Boolean), mine = [], owner = [];
  words.forEach((w, k) => parts(w).forEach(part => { mine.push(part); owner.push(k); }));
  const off = new Set([...differing(mine, parts(other))].map(k => owner[k]));
  return words.map((w, k) => off.has(k) ? `<mark>${esc(w)}</mark>` : esc(w)).join(" ");
}

async function load() {
  try { marks = JSON.parse(localStorage.getItem("listen-marks") || "{}"); } catch (e) {}
  try {
    const answer = await fetch("marks", { cache: "no-store" });
    if (answer.ok) { server = true; const kept = await answer.json(); marks = Object.keys(kept).length ? kept : marks; }
  } catch (e) {}
  start();
}
let sending = false, again = false;
function save() {
  try { localStorage.setItem("listen-marks", JSON.stringify(marks)); } catch (e) {}
  if (!server) { $("saved").textContent = "Answers are kept in this browser."; return; }
  // One request at a time, and the latest answers always go out last.
  if (sending) { again = true; return; }
  sending = true; again = false;
  fetch("marks", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(marks) })
    .then(r => { $("saved").textContent = r.ok ? "Saved on this Mac." : "Not saved."; })
    .catch(() => { $("saved").textContent = "Not saved: the page's server is not running."; })
    .finally(() => { sending = false; if (again) save(); });
}
const done = () => CLIPS.filter(c => marks[c.id]).length;
const firstOpen = () => { const k = CLIPS.findIndex(c => !marks[c.id]); return k < 0 ? CLIPS.length : k; };
function frame() {
  $("bar").firstElementChild.style.width = (100 * done() / CLIPS.length) + "%";
  $("count").textContent = at >= 0 && at < CLIPS.length ? `${at + 1} of ${CLIPS.length}` : `${done()} of ${CLIPS.length} answered`;
}
function start() {
  at = -1; if (audio) audio.pause();
  const answered = done();
  $("where").textContent = ""; $("hint").textContent = "";
  $("stage").className = "middle";
  $("stage").innerHTML = `<h1>Listen to the labels</h1>
    <p>Two models listen to every clip. The first one writes the text, and the second one writes its own. When they agree, the clip is kept, and the first text is what our model learns from. When they disagree, the clip is dropped.</p>
    <p>You hear one clip at a time and press one key. Commas and capital letters do not count.</p>
    <p class="soft">${CLIPS.length} clips, Russian and English, about ten minutes.${answered ? ` You answered ${answered} already.` : ""}</p>
    <p><button class="go" id="begin">${answered && answered < CLIPS.length ? "Continue" : answered ? "See the result" : "Start"} <kbd>Enter</kbd></button></p>`;
  $("begin").onclick = () => show(firstOpen());
  frame();
}
function show(k) {
  if (audio) audio.pause();
  if (k >= CLIPS.length) return finish();
  at = Math.max(0, k);
  const clip = CLIPS[at], picked = (marks[clip.id] || {}).mark;
  $("where").textContent = `${clip.language}, ${KIND[clip.kind]}`;
  $("stage").className = "";
  const texts = clip.kind === "kept"
    ? `<div class="text">${marked(clip.texts[0], null)}</div>`
    : `<div class="who">First model</div><div class="text">${marked(clip.texts[0], clip.texts[1])}</div>
       <div class="who">Second model</div><div class="text">${marked(clip.texts[1], clip.texts[0])}</div>`;
  $("stage").innerHTML = `<audio controls src="data:audio/mp4;base64,${clip.audio}"></audio>${texts}
    <div class="ask">${clip.kind === "kept" ? "Is this what was said?" : "Which text is what was said?"}</div>
    <div class="answers">${ANSWERS[clip.kind].map(([value, label], n) =>
      `<button data-value="${value}" class="${picked === value ? "picked" : ""}"><kbd>${n + 1}</kbd>${label}</button>`).join("")}</div>`;
  $("stage").querySelectorAll("button").forEach(b => b.onclick = () => answer(b.dataset.value));
  audio = $("stage").querySelector("audio");
  audio.play().catch(() => {});
  $("hint").innerHTML = `Space plays it again. <a href="#" id="back">Back</a> is the left arrow.`;
  $("back").onclick = e => { e.preventDefault(); show(at - 1); };
  frame();
}
let moving = false;
function answer(value) {
  // One answer for one clip: a second press before the next clip is shown does nothing.
  if (moving) return;
  moving = true;
  const clip = CLIPS[at], next = at + 1;
  marks[clip.id] = { mark: value, kind: clip.kind, language: clip.language, at: new Date().toISOString() };
  save();
  $("stage").querySelectorAll("button").forEach(b => b.classList.toggle("picked", b.dataset.value === value));
  frame();
  setTimeout(() => { moving = false; show(next); }, 160);
}
function finish() {
  at = CLIPS.length; if (audio) audio.pause();
  const rows = [];
  for (const language of [...new Set(CLIPS.map(c => c.language))]) for (const kind of ["kept", "dropped"]) {
    const mine = CLIPS.filter(c => c.language === language && c.kind === kind);
    const count = value => mine.filter(c => (marks[c.id] || {}).mark === value).length;
    rows.push(`<tr><td>${language}, ${KIND[kind]}</td><td>${mine.length}</td><td>${ANSWERS[kind].map(([value, label]) => `${label.toLowerCase()} ${count(value)}`).join(", ")}</td></tr>`);
  }
  $("where").textContent = ""; $("hint").innerHTML = `<a href="#" id="again">${CLIPS.length - done() ? "Go to the first clip without an answer" : "Go through the clips again"}</a>`;
  $("stage").className = "middle";
  const open = CLIPS.length - done();
  $("stage").innerHTML = `<h1>${open ? `${open} clips have no answer yet.` : "Done. Thank you."}</h1>
    <table><tr><th>Clips</th><th>Count</th><th>Your answers</th></tr>${rows.join("")}</table>
    <p class="soft">${server ? "The answers are saved on this Mac, and Claude reads them from there." : "The answers are kept in this browser."}</p>`;
  $("again").onclick = e => { e.preventDefault(); show(open ? firstOpen() : 0); };
  frame();
}
document.addEventListener("keydown", e => {
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  if (at < 0) { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); show(firstOpen()); } return; }
  if (at >= CLIPS.length) return;
  const answers = ANSWERS[CLIPS[at].kind];
  if (e.key >= "1" && e.key <= String(answers.length)) { e.preventDefault(); answer(answers[Number(e.key) - 1][0]); }
  else if (e.key === " ") { e.preventDefault(); if (audio.paused) { if (audio.ended) audio.currentTime = 0; audio.play(); } else { audio.currentTime = 0; } }
  else if (e.key === "ArrowLeft" && !moving) { e.preventDefault(); show(at - 1); }
  else if (e.key === "ArrowRight" && !moving && marks[CLIPS[at].id]) { e.preventDefault(); show(at + 1); }
});
load();
</script></body></html>
"""

MARKS = {"kept": ["ok", "wrong", "unsure"], "dropped": ["first", "second", "both", "neither", "unsure"]}


def rows(path: Path) -> list[dict]:
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def aac(wav: str, offset: float, duration: float, folder: Path) -> str:
    cut = folder / "cut.wav"
    out = folder / "clip.m4a"
    # A clip can be a piece of a longer file, so the piece is written out first.
    with wave.open(wav) as source:
        rate = source.getframerate()
        source.setpos(min(int(offset * rate), source.getnframes()))
        frames = source.readframes(int(duration * rate) if duration else source.getnframes())
        with wave.open(str(cut), "wb") as piece:
            piece.setnchannels(source.getnchannels())
            piece.setsampwidth(source.getsampwidth())
            piece.setframerate(rate)
            piece.writeframes(frames)
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", "-b", "40000", str(cut), str(out)], check=True, capture_output=True)
    return base64.b64encode(out.read_bytes()).decode()


def sample(labels: Path, kept_count: int, dropped_count: int, seed: int) -> tuple[list[dict], list[dict]]:
    """The same clips for the same seed: kept ones, then dropped ones that have a first text."""
    rng = random.Random(seed)
    durations = {r["id"]: float(r.get("duration") or 0) for r in rows(labels / "labels.jsonl")} if (labels / "labels.jsonl").exists() else {}

    def length(r: dict) -> float:
        return float(r.get("duration") or durations.get(r.get("id"), 0))

    kept = [r for r in rows(labels / "train.jsonl") if 4 <= length(r) <= 20]
    dropped = [r for r in rows(labels / "dropped.jsonl") if 4 <= length(r) <= 20 and (r.get("plain") or r.get("qwen"))]
    return rng.sample(kept, min(kept_count, len(kept))), rng.sample(dropped, min(dropped_count, len(dropped)))


def clip(row: dict, kind: str, language: str, folder: Path) -> dict:
    audio = aac(row.get("audio") or row["path"], float(row.get("offset") or 0), float(row.get("duration") or 0), folder)
    texts = [row["text"]] if kind == "kept" else [row.get("plain") or row.get("qwen") or "", row.get("e2e") or row.get("check") or ""]
    return {"id": row["id"], "language": language, "kind": kind, "texts": texts, "audio": audio}


def build(args) -> int:
    clips = []
    with tempfile.TemporaryDirectory() as tmp:
        for item in args.set:
            language, _, labels = item.partition("=")
            kept, dropped = sample(Path(labels).expanduser(), args.kept, args.dropped, args.seed)
            clips += [clip(r, "kept", language, Path(tmp)) for r in kept] + [clip(r, "dropped", language, Path(tmp)) for r in dropped]
    args.out.mkdir(parents=True, exist_ok=True)
    page = args.out / "listen.html"
    page.write_text(PAGE.replace("__CLIPS__", json.dumps(clips, ensure_ascii=False).replace("</", "<\\/")))
    counts = collections.Counter((c["language"], c["kind"]) for c in clips)
    print(f"{page}: {len(clips)} clips, {page.stat().st_size / 1e6:.1f} MB; " + ", ".join(f"{l} {k} {n}" for (l, k), n in counts.items()))
    return 0


def valid(marks) -> bool:
    return isinstance(marks, dict) and all(
        isinstance(k, str) and isinstance(v, dict) and v.get("kind") in MARKS and v.get("mark") in MARKS[v["kind"]] for k, v in marks.items())


def serve(args) -> int:
    folder = args.dir.resolve()
    marks = folder / "marks.json"
    writing = threading.Lock()

    class Handler(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *a, **k):
            super().__init__(*a, directory=str(folder), **k)

        def do_GET(self):
            if self.path.split("?")[0].rstrip("/").endswith("/marks"):
                body = marks.read_bytes() if marks.exists() else b"{}"
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            super().do_GET()

        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            if not self.path.rstrip("/").endswith("/marks") or not 0 < length < 1_000_000:
                self.send_error(400)
                return
            try:
                data = json.loads(self.rfile.read(length))
            except ValueError:
                data = None
            if not valid(data):
                self.send_error(400)
                return
            with writing:
                partial = marks.with_suffix(".json.part")
                partial.write_text(json.dumps(data, indent=1, ensure_ascii=False) + "\n")
                partial.replace(marks)
            body = json.dumps({"saved": len(data)}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    with http.server.ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as server:
        print(f"http://localhost:{args.port}/listen.html  (answers in {marks})", flush=True)
        server.serve_forever()
    return 0


def result(args) -> int:
    path = args.dir / "marks.json"
    marks = json.loads(path.read_text()) if path.exists() else {}
    counts: dict = collections.defaultdict(collections.Counter)
    for mark in marks.values():
        counts[(mark.get("language", "?"), mark["kind"])][mark["mark"]] += 1
    print(f"{len(marks)} answers in {path}")
    for (language, kind), found in sorted(counts.items()):
        print(f"  {language:8s} {kind:8s} " + ", ".join(f"{name} {found[name]}" for name in MARKS[kind]))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    b = commands.add_parser("build")
    b.add_argument("--set", action="append", required=True, metavar="LANGUAGE=DIR")
    b.add_argument("--out", type=Path, required=True)
    b.add_argument("--kept", type=int, default=15)
    b.add_argument("--dropped", type=int, default=8)
    b.add_argument("--seed", type=int, default=1)
    s = commands.add_parser("serve")
    s.add_argument("--dir", type=Path, required=True)
    s.add_argument("--port", type=int, default=8824)
    r = commands.add_parser("result")
    r.add_argument("--dir", type=Path, required=True)
    args = parser.parse_args()
    return {"build": build, "serve": serve, "result": result}[args.command](args)


if __name__ == "__main__":
    raise SystemExit(main())
