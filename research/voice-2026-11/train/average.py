#!/usr/bin/env python3
"""The last K checkpoints of a run, averaged and blended with the model the run started from,
written as an engine file.

    $TRAIN_PY average.py --run $TRAIN_ROOT/out/train/NAME --last 5 --alpha 0.5 --out DIR
    $TRAIN_PY average.py --run $TRAIN_ROOT/out/train/NAME --last 5 --sweep 0.3 0.4 0.5 0.6 0.7 \
        --test M1.jsonl M2.jsonl --limit 200 --out DIR

  * The checkpoints are train.py's (<run>/checkpoints/step-*/weights.pt, the trainable values;
    keep enough of them with train.py --keep-checkpoints K). They are averaged in float64 and
    stored in float32.
  * The blend is start + alpha x (average - start): alpha 0 gives the starting model back and
    alpha 1 the plain average. The start is Ultra, or Ultra with the Hebrew rows when the run
    used --extend-vocab (from the checkpoint's own flags), so new rows blend with where they began.
  * --sweep scores each alpha on the test manifests (any use; greedy decoding in PyTorch, which
    equals the engine's full-precision result; word errors after casefolding and dropping
    punctuation, each manifest weighted equally) and keeps the best. Only the kept one is written.
  * The engine file: the GGUF F32 and Q4_K_M, as step7_export.py and extend_vocab.py write them.
    Run the Q4_K_M through asr-bench or engine_run.py for the real gate.
"""
from __future__ import annotations

import argparse
import gc
import json
import shutil
import time
from pathlib import Path

import torch

import ultra
from data.audio import read_clip
from data.manifest import manifest_files, read_rows
from data.word_times import edits, norm


def checkpoints(run: Path, last: int) -> list[Path]:
    found = sorted((run / "checkpoints").glob("step-*/weights.pt"))
    if len(found) < last:
        raise SystemExit(f"{run} has {len(found)} checkpoints with weights, {last} asked for "
                         "(train.py keeps --keep-checkpoints of them)")
    return found[-last:]


def averaged(paths: list[Path]) -> dict[str, torch.Tensor]:
    total = None
    for path in paths:
        state = torch.load(path, map_location="cpu", weights_only=True)
        if total is None:
            total = {k: v.double() for k, v in state.items()}
        elif set(state) != set(total):
            raise SystemExit(f"{path} holds other tensors than {paths[0]}")
        else:
            for key, value in state.items():
                total[key] += value.double()
        del state
    return {k: (v / len(paths)).float() for k, v in total.items()}


def run_flags(path: Path) -> dict:
    return torch.load(path.parent / "state.pt", map_location="cpu", weights_only=False)["args"]


def word_errors(model, rows: list[dict]) -> float:
    errors = words = 0
    with torch.no_grad():
        for row in rows:
            wave = read_clip(row["audio"], row["offset"], int(round(row["duration"] * 16000)))
            feats, feat_len = ultra.features(model, [wave])
            encoded, encoded_len = ultra.encode(model, feats, feat_len, masking="kestrel")
            hypothesis = [w for w in (norm(x) for x in ultra.text_of(model, ultra.greedy_tdt(
                model, encoded[0, : int(encoded_len[0])], "global")).split()) if w]
            reference = [w for w in (norm(x) for x in row["text"].split()) if w]
            errors += edits(reference, hypothesis)
            words += len(reference)
    return errors / max(words, 1)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--run", type=Path, required=True, help="a train.py output folder")
    parser.add_argument("--last", type=int, default=5)
    parser.add_argument("--alpha", type=float, default=None, help="the trained weights' share")
    parser.add_argument("--sweep", type=float, nargs="+", default=None)
    parser.add_argument("--test", type=Path, nargs="+", default=[], help="manifests the sweep scores on")
    parser.add_argument("--limit", type=int, default=0, help="clips per test manifest (0: all)")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--no-quantize", action="store_true")
    args = parser.parse_args()
    if (args.alpha is None) == (args.sweep is None):
        parser.error("give --alpha or --sweep")
    if args.sweep and not args.test:
        parser.error("--sweep needs --test manifests")

    ultra.setup_torch()
    ultra.quiet_nemo()
    started = time.perf_counter()
    paths = checkpoints(args.run, args.last)
    flags = run_flags(paths[-1])
    average = averaged(paths)
    model, _ = ultra.load_ultra()
    if flags.get("extend_vocab"):
        import extend_vocab

        extend_vocab.extend(model)
    start = {k: model.get_parameter(k).detach().clone() for k in average}

    def blend(alpha: float) -> None:
        with torch.no_grad():
            for key, value in average.items():
                model.get_parameter(key).copy_(start[key] + alpha * (value - start[key]))

    model.eval()
    report = {"run": str(args.run), "checkpoints": [str(p.parent.name) for p in paths], "extend_vocab": bool(flags.get("extend_vocab")),
              "trainable_tensors": len(average), "moved_by_training": {}}
    for key in average:
        change = float((average[key] - start[key]).norm() / (start[key].norm() + 1e-12))
        report["moved_by_training"][key.split(".")[0]] = max(report["moved_by_training"].get(key.split(".")[0], 0.0), change)
    if args.sweep:
        tests = {}
        for manifest in args.test:
            rows = [r for path in manifest_files(manifest) for r in read_rows(path)]
            tests[manifest.stem] = rows[: args.limit] if args.limit else rows
        report["sweep"] = {}
        for alpha in [0.0] + list(args.sweep):
            blend(alpha)
            scores = {name: word_errors(model, rows) for name, rows in tests.items()}
            report["sweep"][str(alpha)] = {"word_errors": scores, "mean": sum(scores.values()) / len(scores)}
            print(f"alpha {alpha}: {json.dumps(report['sweep'][str(alpha)])}", flush=True)
        best = min(args.sweep, key=lambda a: report["sweep"][str(a)]["mean"])
        report["clips_per_test"] = {name: len(rows) for name, rows in tests.items()}
        report["note"] = "alpha 0.0 is the starting model, scored for comparison; it is never the one kept"
    else:
        best = args.alpha
    report["alpha"] = best
    blend(best)

    args.out.mkdir(parents=True, exist_ok=True)
    if flags.get("extend_vocab"):
        import extend_vocab

        hf = Path(extend_vocab.export(model, args.out)["hf"])
        del model, start
        gc.collect()
        report["files"] = extend_vocab.convert(hf, args.out, quantize=not args.no_quantize)
    else:
        hf = ultra.export_hf(model, args.out / "hf")
        del model, start
        gc.collect()
        f32 = ultra.to_gguf(hf, args.out)
        report["files"] = {"f32": str(f32)}
        if not args.no_quantize:
            report["files"]["q4km"] = str(ultra.quantize(f32, args.out / "q4km" / "parakeet-ultra-Q4_K_M.gguf"))
    shutil.rmtree(hf)
    report["seconds"] = time.perf_counter() - started
    (args.out / "average.json").write_text(json.dumps(report, indent=1) + "\n")
    results = Path(__file__).resolve().parent / "results"
    (results / f"average_{args.out.name}.json").write_text(json.dumps(report, indent=1) + "\n")
    print(json.dumps(report, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
