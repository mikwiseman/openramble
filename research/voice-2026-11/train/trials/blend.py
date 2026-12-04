#!/usr/bin/env python3
"""The weights average.py chose, as a file eval.sh measures: the last K checkpoints averaged
(average.py's own functions) and blended with the starting model at average.json's alpha.

    $TRAIN_PY trials/blend.py RUN_FOLDER K FINAL_FOLDER

Writes FINAL_FOLDER/weights.pt: the trained tensors only, as a checkpoint's weights.pt holds
them; recognize.py takes every other tensor from Ultra (or from Ultra extended, eval.sh
--extend-vocab, when the run extended the vocabulary).
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

import torch  # noqa: E402

import ultra  # noqa: E402
from average import averaged, checkpoints, run_flags  # noqa: E402


def main() -> int:
    run, last, out = Path(sys.argv[1]), int(sys.argv[2]), Path(sys.argv[3])
    alpha = json.loads((out / "average.json").read_text())["alpha"]
    paths = checkpoints(run, last)
    average = averaged(paths)
    model, _ = ultra.load_ultra()
    if run_flags(paths[-1]).get("extend_vocab"):
        import extend_vocab

        extend_vocab.extend(model)
    with torch.no_grad():
        blended = {k: (model.get_parameter(k).detach() + alpha * (v - model.get_parameter(k).detach())).clone()
                   for k, v in average.items()}
    torch.save(blended, out / "weights.pt")
    print(json.dumps({"alpha": alpha, "checkpoints": [p.parent.name for p in paths], "tensors": len(blended),
                      "file": str(out / "weights.pt")}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
