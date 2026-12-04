#!/usr/bin/env python3
"""Where to put a cut between two words, measured on audio.

9 of 10 word boundaries from Ultra's greedy decoding have no gap: the previous word "ends" on
the frame the next word is emitted. If the model emits a word a little after it begins, a cut
there clips the start of that word. This decodes the same cut clips with the cut points moved
earlier by 0 to 3 frames (80 ms each), or snapped to the quietest 10 ms near the boundary
(word_times.snap_times), each with and without 0.3 s of silence around the clip (which tells a
label that is wrong apart from a model that drops words at an abrupt edge).

    $TRAIN_PY -m data.cut_offsets $TRAIN_ROOT/manifests/mechanics --clips 100 [--only snapped]
Adds its conditions to results/data_cut_offsets.json.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np
import torch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import ultra  # noqa: E402

from .audio import RATE, read_clip  # noqa: E402
from .compose import boundaries, cut  # noqa: E402
from .manifest import manifest_files, read_rows  # noqa: E402
from .word_times import edits, norm, snap_times  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--clips", type=int, default=100)
    parser.add_argument("--seed", type=int, default=0)
    parser.add_argument("--only", choices=["shifted", "snapped"], default=None)
    args = parser.parse_args()
    ultra.setup_torch(args.seed)
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    rows = [r for path in manifest_files(args.manifest) for r in read_rows(path) if r.get("word_times")]
    rng = np.random.default_rng(args.seed)
    cuts = []
    for index in rng.permutation(len(rows)):
        item = cut(rows[index], rng)
        if item is not None:
            cuts.append((rows[index], item))
        if len(cuts) == args.clips:
            break

    def words(wave):
        feats, feat_len = ultra.features(model, [wave])
        with torch.no_grad():
            encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
        tokens = ultra.greedy_tdt(model, encoded[0, : int(encoded_len[0])], "global")
        return [w for w in (norm(x) for x in ultra.text_of(model, tokens).split()) if w]

    out = HERE.parent / "results" / "data_cut_offsets.json"
    results = json.loads(out.read_text())["results"] if out.exists() else {}
    pad = np.zeros(int(0.3 * RATE), dtype=np.float32)
    conditions = ([] if args.only == "snapped" else [(f, f, False) for f in (0, 1, 2, 3)] + [(0, 1, False)]) + \
                 ([] if args.only == "shifted" else [(0, 0, True)])
    if args.only == "snapped":
        conditions.insert(0, (0, 1, False))       # the best fixed shifts seen, measured beside the snapped cuts
    for start_frames, end_frames, snapped in conditions:
        for padded in (False, True):
            errors = total = first = last = inserted_after = inserted_before = 0
            for row, item in cuts:
                part = item.parts[0]
                start = part["offset"] - row["offset"]
                end = start + part["samples"] / RATE
                if snapped:
                    whole = read_clip(row["audio"], row["offset"], int(round(row["duration"] * RATE)))
                    marks = dict(boundaries({**row, "word_times": snap_times(whole, row["word_times"])}))
                    first_word, last_word = (int(x) for x in item.id.rsplit(":", 1)[1].split("-"))
                    start = marks[first_word] if start > 0 else 0.0
                    end = marks[last_word] if end < row["duration"] - 1e-6 else end
                start = max(0.0, start - 0.08 * start_frames) if start > 0 else 0.0     # move only real cut points
                end = end - 0.08 * end_frames if end < row["duration"] - 1e-6 else end
                wave = read_clip(row["audio"], row["offset"] + start, int(round((end - start) * RATE)))
                hypothesis = words(np.concatenate([pad, wave, pad]) if padded else wave)
                label = [w for w in (norm(x) for x in item.text.split()) if w]
                errors += edits(label, hypothesis)
                total += len(label)
                first += bool(hypothesis) and hypothesis[0] == label[0]
                last += bool(hypothesis) and hypothesis[-1] == label[-1]
                inserted_after += len(hypothesis) > 0 and label[-1] in hypothesis[:-1]
                inserted_before += len(hypothesis) > 0 and label[0] in hypothesis[1:]
            key = ("snapped to the quietest point" if snapped else f"{start_frames} frames earlier"
                   if start_frames == end_frames else f"start {start_frames}, end {end_frames} frames earlier") + \
                (", 0.3 s silence around" if padded else "")
            results[key] = {"word_errors": errors / total, "first_word_first": first / len(cuts),
                            "last_word_last": last / len(cuts), "a_word_after_the_last_label_word": inserted_after / len(cuts),
                            "a_word_before_the_first_label_word": inserted_before / len(cuts)}
            print(key, json.dumps(results[key]), flush=True)
    summary = {"clips": len(cuts), "kinds": "start, end and both cuts as compose.cut draws them", "results": results}
    out.parent.mkdir(exist_ok=True)
    out.write_text(json.dumps(summary, indent=1) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
