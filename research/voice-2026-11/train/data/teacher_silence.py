#!/usr/bin/env python3
"""What Ultra writes for silence, which is what the teacher hears where the student hears only
other people.

    $TRAIN_PY -m data.teacher_silence [--clips 10]

In distillation (train.py --mode distill --teacher live) the teacher hears the clean clip. For an
item without a speaker, and for the stretches the crowd adds before and after the speaker, the
loader gives it silence of the same length (corrupt.teacher). That choice is sound only if Ultra
writes nothing for silence, and writes the same words for a clip with silence around it. This
script checks both on the frozen FLEURS clips (5 s of silence before and after each), in the two
forms the front end gives silence:

    evaluation   exact zeros. NeMo's per-feature normalization turns a clip of zeros into features
                 of zeros.
    training     the front end adds its dither (1e-5) first, so a clip of zeros becomes white
                 noise at that level, and the normalization brings it to the usual scale. This is
                 what the teacher sees during training steps.

Writes results/data_teacher_silence.json.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

import numpy as np
import torch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import ultra  # noqa: E402

RATE = 16000


def words(text: str) -> list[str]:
    """The words alone: lower case, no punctuation."""
    return re.findall(r"\w+", text.lower())


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--clips", type=int, default=10, help="frozen FLEURS clips, half English and half Russian")
    parser.add_argument("--out", type=Path, default=HERE.parent / "results" / "data_teacher_silence.json")
    args = parser.parse_args()
    ultra.setup_torch(0)
    ultra.quiet_nemo()
    model, _ = ultra.load_ultra()
    model.eval()

    def written(wave: np.ndarray, dither: bool, seed: int = 0) -> str:
        model.preprocessor.train(dither)              # NeMo adds its dither only in training mode
        torch.manual_seed(seed)
        feats, feat_len = ultra.features(model, [wave], "cpu")
        model.preprocessor.eval()
        with torch.no_grad():
            encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
        return ultra.text_of(model, ultra.greedy_tdt(model, encoded[0, : int(encoded_len[0])], "global"))

    silence = []
    for seconds in (2, 5, 10, 20, 30):
        zeros = np.zeros(seconds * RATE, dtype=np.float32)
        silence.append({"seconds": seconds, "evaluation": written(zeros, False),
                        "training": [written(zeros, True, seed) for seed in range(3)]})
        print(json.dumps(silence[-1], ensure_ascii=False), flush=True)

    clips = []
    rows = sorted(ultra.scorecard_inputs("fleurs"), key=lambda c: c["rank"])
    for language in ("en", "ru"):
        for clip in [c for c in rows if c["language"] == language][: args.clips // 2]:
            wave = ultra.load_wav(clip["path"])
            around = np.concatenate([np.zeros(5 * RATE, np.float32), wave, np.zeros(5 * RATE, np.float32)])
            row = {"id": clip["id"], "language": language, "seconds": len(wave) / RATE}
            for mode, dither in (("evaluation", False), ("training", True)):
                alone, padded = written(wave, dither), written(around, dither)
                row[mode] = {"same_text": alone == padded, "same_words": words(alone) == words(padded),
                             "alone": alone, "with_silence": padded}
            clips.append(row)
            print(json.dumps({"id": row["id"], **{m: [row[m]["same_text"], row[m]["same_words"]]
                                                  for m in ("evaluation", "training")}}), flush=True)
    result = {
        "what": "Ultra in PyTorch on the CPU, greedy decoding with kestrel's masks: what it writes for silence, and "
                "whether 5 s of silence before and after a clip change its text",
        "words_written_for_silence": {mode: sum(len(text.split()) for row in silence
                                                for text in ([row[mode]] if mode == "evaluation" else row[mode]))
                                      for mode in ("evaluation", "training")},
        "clips": len(clips),
        "clips_with_the_same_words": {mode: sum(row[mode]["same_words"] for row in clips) for mode in ("evaluation", "training")},
        "clips_with_the_same_text": {mode: sum(row[mode]["same_text"] for row in clips) for mode in ("evaluation", "training")},
        "silence": silence, "by_clip": clips}
    args.out.parent.mkdir(exist_ok=True)
    args.out.write_text(json.dumps(result, ensure_ascii=False, indent=1) + "\n")
    print(json.dumps({k: result[k] for k in ("words_written_for_silence", "clips", "clips_with_the_same_words", "clips_with_the_same_text")}))
    print(f"wrote {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
