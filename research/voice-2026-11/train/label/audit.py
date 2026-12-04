#!/usr/bin/env python3
"""Order a label folder's kept clips by how much a third model disagrees with the label.

    $TRAIN_PY label/audit.py --dir DIR --lang en|ru|he [--model FILE] [--backend auto] [--batch-size 16]

DIR is a folder a labeller wrote (label_en.py, merge_ru.py, label_he.py): its train.jsonl holds
the clips the label rule kept, each with its label. Two models already agreed on every one of
them, so a wrong label is one both got wrong. A third model that had no part in the label is
the cheapest way to find those: where it writes other words, a person should listen first.

    en, ru   Parakeet Ultra as the app ships it. It is neither teacher nor check, and label_en.py
             and study/yield_study.py already keep its texts in DIR/ultra.jsonl.
    he       OpenAI's Whisper large-v3-turbo, told the language. Ultra writes no Hebrew. The
             teacher is ivrit.ai's Whisper and the check is the Hebrew Parakeet.

The model runs through the fork's transcribe-cli on the kept clips its file in DIR lacks
(ultra.jsonl, or audit-<model file>.jsonl for another model), so a second run costs nothing.

Writes DIR/audit.jsonl, one row per kept clip, the most doubtful first:

    {"id", "disagreement", "label", "heard", "model"}

`disagreement` is the third model's word error rate against the label, compared as the language's
label rule compares words: English and Russian with the scorecard's norm (Russian with ё as е),
Hebrew with label_he.normalize. 0 means the same words, and 1 or more means none of them, or
nothing written. `heard` is what the third model wrote. A written number against a spelled one
counts as a difference. Prints the counts.
"""
from __future__ import annotations

import argparse
import json
import shutil
from pathlib import Path

import teachers
from label_en import norm, word_errors
from label_he import normalize

MODELS = {"en": "parakeet-ultra", "ru": "parakeet-ultra", "he": "whisper-large-v3-turbo"}


def words(text: str, lang: str) -> list[str]:
    if lang == "he":
        return normalize(text).split()
    return norm(text.replace("ё", "е").replace("Ё", "Е")).split()


def disagreement(label: str, heard: str, lang: str) -> float:
    reference = words(label, lang)
    return word_errors(reference, words(heard, lang)) / max(1, len(reference))


def audit(folder: Path, lang: str, model: Path | None, backend: str, batch_size: int, chunk: int = 2000) -> dict:
    model = model or teachers.gguf_path(MODELS[lang])
    ultra = model.name == teachers.gguf_path("parakeet-ultra").name
    sink = folder / ("ultra.jsonl" if ultra else f"audit-{model.stem}.jsonl")
    clips = teachers.read_manifest(folder / "train.jsonl")
    done = teachers.read_rows(sink)
    queue = [clip for clip in clips if clip["id"] not in done]
    scratch = folder / ".wav"
    while queue:
        part, queue = queue[:chunk], queue[chunk:]
        files = teachers.cli_paths(part, scratch)
        replies = teachers.run_cli(model, list(dict.fromkeys(files[clip["id"]] for clip in part)), folder / ".audit.list",
                                   backend, batch_size, language=None if ultra else lang)
        rows, again = [], []
        for clip in part:
            reply = replies.get(files[clip["id"]])
            if reply is None:                     # transcribe-cli stopped before this clip: run it again
                again.append(clip)
                continue
            rows.append({"id": clip["id"], "text": reply.get("text", "")} | ({"error": reply["error"]} if reply.get("error") else {}))
        teachers.append_rows(sink, rows)
        shutil.rmtree(scratch, ignore_errors=True)
        queue = again + queue
        print(f"{model.stem}: {len(clips) - len(queue)}/{len(clips)} clips", flush=True)
    heard = teachers.read_rows(sink, repair=False)
    rows = []
    for clip in clips:
        text = "" if heard[clip["id"]].get("error") else heard[clip["id"]].get("text", "")
        rows.append({"id": clip["id"], "disagreement": round(disagreement(clip["text"], text, lang), 4), "label": clip["text"],
                     "heard": text, "model": model.stem})
    rows.sort(key=lambda row: (-row["disagreement"], row["id"]))
    (folder / "audit.jsonl").write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows))
    differ = [row for row in rows if row["disagreement"] > 0]
    return {"clips": len(rows), "clips_that_differ": len(differ), "share_that_differ": len(differ) / len(rows) if rows else None,
            "over_0.2": sum(row["disagreement"] > 0.2 for row in rows), "model": str(model), "wrote": str(folder / "audit.jsonl")}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dir", type=Path, required=True, help="a label folder with train.jsonl")
    parser.add_argument("--lang", required=True, choices=sorted(MODELS))
    parser.add_argument("--model", type=Path, default=None, help="another GGUF file for the third model")
    parser.add_argument("--backend", default="auto", help="transcribe-cli --backend")
    parser.add_argument("--batch-size", type=int, default=16, help="transcribe-cli --batch-size")
    args = parser.parse_args()
    print(json.dumps(audit(args.dir, args.lang, args.model, args.backend, args.batch_size), indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
