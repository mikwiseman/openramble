#!/usr/bin/env python3
"""A page for listening to labelled clips: what a person hears next to what the teachers wrote.

    python3 label/review.py --labels DIR --language ru --out FILE.html [--kept 15] [--dropped 8] [--seed 1]

DIR holds train.jsonl (the clips the label rule kept, with the label) and dropped.jsonl (the
clips it dropped, with both teachers' texts), as merge_ru.py and label_en.py write them. The page
is one file: the audio is inside it, as AAC made by macOS's afconvert. It picks clips of 4 to
20 seconds with a fixed seed, so two people look at the same sample. A mark on a clip is kept in
the browser only, and the page counts the marks.

Numbers cannot show a label that is wrong in a way both teachers share. Listening can.
"""
from __future__ import annotations

import argparse
import base64
import html
import json
import random
import subprocess
import tempfile
import wave
from pathlib import Path

PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Listen to the labels</title>
<style>
:root {{ --ink: #1b1b1a; --soft: #6f6e69; --line: #e6e4dd; --page: #fbfaf7; --bad: #b3261e; --ok: #1e6b3a; }}
@media (prefers-color-scheme: dark) {{ :root {{ --ink: #eceae4; --soft: #9a988f; --line: #33322e; --page: #161614; --bad: #ff8a80; --ok: #7bd69b; }} }}
body {{ background: var(--page); color: var(--ink); font: 17px/1.55 -apple-system, system-ui, sans-serif; margin: 0; }}
main {{ max-width: 720px; margin: 0 auto; padding: 56px 20px 120px; }}
h1 {{ font: 400 34px/1.2 "New York", Georgia, serif; margin: 0 0 10px; }}
h2 {{ font: 400 23px/1.3 "New York", Georgia, serif; margin: 64px 0 6px; }}
p.note {{ color: var(--soft); margin: 0 0 8px; }}
article {{ border-top: 1px solid var(--line); padding: 26px 0 22px; }}
audio {{ width: 100%; height: 36px; margin-bottom: 14px; }}
.text {{ font-size: 19px; }}
.who {{ color: var(--soft); font-size: 13px; letter-spacing: .02em; margin: 14px 0 2px; }}
label {{ display: inline-flex; gap: 8px; align-items: center; color: var(--soft); font-size: 14px; margin-top: 14px; cursor: pointer; }}
input:checked + span {{ color: var(--bad); }}
#tally {{ position: fixed; left: 0; right: 0; bottom: 0; background: var(--page); border-top: 1px solid var(--line);
  padding: 14px 20px; text-align: center; font-size: 15px; }}
</style></head><body><main>
<h1>Listen to the labels: {language}</h1>
<p class="note">Two models listen to every clip. The first one writes the text. The second one writes its own text. When the two agree, the clip is kept, and the first text is what our model learns from. When they disagree, the clip is dropped.</p>
<p class="note">You are the check on both. It takes about ten minutes.</p>
<h2>Kept for training</h2>
<p class="note">{kept_count} clips the two models agreed on. Play a clip and read its label. Tick it when a word is wrong, missing or added. Commas and capital letters do not count.</p>
{kept}
<h2>Dropped</h2>
<p class="note">{dropped_count} clips the two models disagreed on, so they are not used. Play a clip and compare the first text with what you hear. Tick it only when the first text is exactly what was said. A tick means we threw away a good clip.</p>
{dropped}
</main><div id="tally"></div>
<script>
const boxes = [...document.querySelectorAll("input[type=checkbox]")];
function tally() {{
  const count = kind => boxes.filter(b => b.dataset.kind === kind && b.checked).length;
  document.getElementById("tally").textContent =
    `Kept clips with a wrong label: ${{count("kept")}} of {kept_count}.  Dropped clips whose first text was right: ${{count("dropped")}} of {dropped_count}.  These two numbers are the result.`;
}}
boxes.forEach(b => {{
  try {{ b.checked = localStorage.getItem("review-" + b.id) === "1"; }} catch (e) {{}}
  b.addEventListener("change", () => {{ try {{ localStorage.setItem("review-" + b.id, b.checked ? "1" : "0"); }} catch (e) {{}} tally(); }});
}});
tally();
</script></body></html>
"""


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


def card(index: int, kind: str, clip: dict, texts: list[tuple[str, str]], ask: str, folder: Path) -> str:
    audio = aac(clip.get("audio") or clip["path"], float(clip.get("offset") or 0), float(clip.get("duration") or 0), folder)
    body = "".join(f'<div class="who">{html.escape(who)}</div><div class="text">{html.escape(text)}</div>' for who, text in texts)
    return (f'<article><audio controls preload="none" src="data:audio/mp4;base64,{audio}"></audio>{body}'
            f'<label><input type="checkbox" id="{kind}-{index}" data-kind="{kind}"><span>{html.escape(ask)}</span></label></article>')


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--labels", type=Path, required=True)
    parser.add_argument("--language", required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--kept", type=int, default=15)
    parser.add_argument("--dropped", type=int, default=8)
    parser.add_argument("--seed", type=int, default=1)
    args = parser.parse_args()
    rng = random.Random(args.seed)
    durations = {r["id"]: float(r.get("duration") or 0) for r in rows(args.labels / "labels.jsonl")} if (args.labels / "labels.jsonl").exists() else {}

    def length(r: dict) -> float:
        return float(r.get("duration") or durations.get(r.get("id"), 0))

    kept = [r for r in rows(args.labels / "train.jsonl") if 4 <= length(r) <= 20]
    dropped = [r for r in rows(args.labels / "dropped.jsonl") if 4 <= length(r) <= 20 and (r.get("plain") or r.get("qwen"))]
    kept = rng.sample(kept, min(args.kept, len(kept)))
    dropped = rng.sample(dropped, min(args.dropped, len(dropped)))
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        kept_html = "".join(card(i, "kept", r, [("the label", r["text"])], "A word is wrong, missing or added", folder) for i, r in enumerate(kept))
        dropped_html = "".join(card(i, "dropped", r, [
            ("the first model, whose text would be the label", r.get("plain") or r.get("qwen") or ""),
            ("the second model, the check", r.get("e2e") or r.get("check") or "")], "The first text is exactly what was said", folder) for i, r in enumerate(dropped))
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(PAGE.format(language=html.escape(args.language), kept=kept_html, dropped=dropped_html,
                                    kept_count=len(kept), dropped_count=len(dropped)))
    print(f"{args.out}: {len(kept)} kept and {len(dropped)} dropped clips, {args.out.stat().st_size / 1e6:.1f} MB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
