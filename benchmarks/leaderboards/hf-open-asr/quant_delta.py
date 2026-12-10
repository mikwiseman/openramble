#!/usr/bin/env python3
"""Measure the exact accuracy and pause-leak delta between F32, Q8_0, and Q4_K_M GGUF files.

Public leaderboards run full-precision checkpoints, while OpenRamble ships Q4_K_M
on Mac and iPhone and Q8_0 on Windows and Linux. This script runs the exact same
clips through each GGUF file with `ore-cli dump` and reports:
  - absolute WER (or wpm on pause-only conditions) with 95% sentence-clustered CIs,
  - paired gap versus the F32 reference with 95% CI and whether zero is excluded,
  - normalized transcript agreement rate against F32.

Example:
    uv run --with jiwer==4.0.0 --with numpy \\
        python3 benchmarks/leaderboards/hf-open-asr/quant_delta.py \\
        --f32 ~/.openramble/voice/hf-publish/gguf/openramble-voice-v3/openramble-voice-v3-F32.gguf \\
        --q4 ~/.openramble/voice/hf-publish/gguf/openramble-voice-v3/openramble-voice-v3-Q4_K_M.gguf \\
        --conditions only_babble4,babble4_5 --limit 10 \\
        --out-dir /tmp/quant-delta-smoke
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
PAUSE_LEAK_DIR = REPO_ROOT / "benchmarks/pause-leak"
sys.path.insert(0, str(PAUSE_LEAK_DIR))

import reproduce  # noqa: E402


def load_jsonl(path: Path) -> dict[str, str]:
    return {
        json.loads(ln)["id"]: json.loads(ln).get("text", "")
        for ln in path.read_text(encoding="utf-8").splitlines()
        if ln.strip()
    }


def normalized_agreement(card, ref_texts: dict[str, str], cand_texts: dict[str, str], clip_ids: list[str]) -> dict:
    exact = 0
    norm_same = 0
    for cid in clip_ids:
        a = ref_texts.get(cid, "")
        b = cand_texts.get(cid, "")
        if a == b:
            exact += 1
        if card.norm(a) == card.norm(b):
            norm_same += 1
    n = len(clip_ids)
    return {
        "clips": n,
        "exact_identical": exact,
        "normalized_identical": norm_same,
        "normalized_agreement_rate": round(norm_same / n, 4) if n else 1.0,
    }


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--f32", type=Path, required=True, help="Full-precision F32 GGUF reference model.")
    parser.add_argument("--q8", type=Path, help="Optional Q8_0 GGUF model to compare against F32.")
    parser.add_argument("--q4", type=Path, required=True, help="Quantized Q4_K_M GGUF model to compare against F32.")
    parser.add_argument("--ore-cli", type=Path, help="Path to ore-cli binary (auto-discovered if omitted).")
    parser.add_argument("--threads", type=int, default=0, help="CPU threads for ore-cli (0 uses default).")
    parser.add_argument(
        "--inputs",
        type=Path,
        default=reproduce.DEFAULT_CROWD_INPUTS,
        help="Path to crowd inputs.json (default: ~/.openramble/voice/boards/crowd/inputs.json).",
    )
    parser.add_argument(
        "--conditions",
        default="only_babble4,babble4_5,after15",
        help="Comma-separated conditions to compare (default: only_babble4,babble4_5,after15).",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=0,
        help="Optional clip limit per language per condition for quick smoke verification.",
    )
    parser.add_argument("--out-dir", type=Path, default=Path("results/quant-delta"), help="Output directory.")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    ore_cli = reproduce.find_ore_cli(args.ore_cli)
    inputs_path = args.inputs.expanduser().resolve()
    if not inputs_path.is_file():
        raise SystemExit(f"Inputs file not found: {inputs_path}")
    inputs = json.loads(inputs_path.read_text(encoding="utf-8"))
    conditions = [c.strip() for c in args.conditions.split(",") if c.strip()]

    models: list[tuple[str, Path]] = [("f32", args.f32.expanduser().resolve())]
    if args.q8 is not None:
        models.append(("q8_0", args.q8.expanduser().resolve()))
    models.append(("q4_k_m", args.q4.expanduser().resolve()))

    for label, path in models:
        if not path.is_file():
            raise SystemExit(f"Missing {label} GGUF file: {path}")

    out_dir = args.out_dir.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    file_meta: dict[str, dict] = {}
    for label, path in models:
        file_meta[label] = {
            "file": path.name,
            "bytes": path.stat().st_size,
            "sha256": reproduce.sha256_file(path),
        }
        t_dir = out_dir / "transcripts" / label
        for cond in conditions:
            if cond not in inputs:
                raise SystemExit(f"Unknown condition {cond!r}. Available: {sorted(inputs)}")
            rows = reproduce.select_rows(inputs[cond], args.limit, by_language=True)
            print(f"[quant_delta] {label} on {cond} ({len(rows)} clips) ...", flush=True)
            reproduce.run_ore_condition(ore_cli, path, rows, t_dir / f"{cond}.jsonl", args.threads)

    card, _, _ = reproduce._load_board_modules()
    f32_dir = out_dir / "transcripts" / "f32"
    comparisons: dict[str, dict] = {}
    for label, _ in models[1:]:
        cand_dir = out_dir / "transcripts" / label
        scored = reproduce.score_crowd(inputs_path, label, cand_dir, conditions, baseline=("f32", f32_dir))
        agreement: dict[str, dict] = {}
        for cond in conditions:
            f32_t = load_jsonl(f32_dir / f"{cond}.jsonl")
            cand_t = load_jsonl(cand_dir / f"{cond}.jsonl")
            for lang in ("en", "ru"):
                cids = [r["id"] for r in inputs[cond] if r["language"] == lang and r["id"] in f32_t and r["id"] in cand_t]
                if cids:
                    agreement.setdefault(cond, {})[lang] = normalized_agreement(card, f32_t, cand_t, cids)
        comparisons[label] = {"scores": scored, "agreement_vs_f32": agreement}

    payload = {
        "schema": "openramble-quant-delta/1",
        "limit": args.limit or None,
        "models": file_meta,
        "comparisons": comparisons,
    }
    json_path = out_dir / "quant_delta.json"
    json_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    md: list[str] = ["# Four-bit versus float32 quantization delta", ""]
    if args.limit:
        md.append(f"> Partial smoke run (`--limit {args.limit}` clips per language). Not for publication.")
        md.append("")
    md.append("| Model | File | Size (MB) | SHA-256 (prefix) |")
    md.append("|---|---|---:|---|")
    for label, meta in file_meta.items():
        md.append(f"| `{label}` | `{meta['file']}` | {meta['bytes'] / 1e6:.1f} | `{meta['sha256'][:12]}` |")
    md.append("")
    md.append("| Variant | Condition | Lang | F32 | Quantized | Gap vs F32 (95% CI) | Shown? | Norm agreement |")
    md.append("|---|---|---|---:|---:|---|---|---:|")
    for label, comp in comparisons.items():
        f32_s = comp["scores"]["f32"]
        cand_s = comp["scores"][label]
        for cond in conditions:
            for lang in ("en", "ru"):
                if cond not in cand_s or lang not in cand_s[cond]:
                    continue
                row = cand_s[cond][lang]
                base = f32_s[cond][lang]
                gap = row.get("against", {})
                agr = comp["agreement_vs_f32"][cond][lang]
                if cond.startswith("only_"):
                    v_base = f"{base['words_per_minute']:.2f} wpm"
                    v_cand = f"{row['words_per_minute']:.2f} wpm"
                    g_val = gap.get("words_per_minute_gap", 0.0)
                    g_ci = gap.get("words_per_minute_gap_margin", [0.0, 0.0])
                    g_str = f"{g_val:+.2f} [{g_ci[0]:+.2f}, {g_ci[1]:+.2f}]"
                    shown = "yes" if gap.get("words_per_minute_gap_shown") else "no"
                else:
                    v_base = f"{base['wer'] * 100:.2f}%"
                    v_cand = f"{row['wer'] * 100:.2f}%"
                    g_val = gap.get("wer_gap", 0.0) * 100
                    g_ci = [x * 100 for x in gap.get("wer_gap_margin", [0.0, 0.0])]
                    g_str = f"{g_val:+.2f} pp [{g_ci[0]:+.2f}, {g_ci[1]:+.2f}]"
                    shown = "yes" if gap.get("wer_gap_shown") else "no"
                md.append(
                    f"| `{label}` | `{cond}` | `{lang}` | {v_base} | {v_cand} | {g_str} | {shown} | "
                    f"{agr['normalized_identical']}/{agr['clips']} ({agr['normalized_agreement_rate'] * 100:.1f}%) |"
                )
    md_text = "\n".join(md) + "\n"
    md_path = out_dir / "quant_delta.md"
    md_path.write_text(md_text, encoding="utf-8")
    print(md_text)
    print(f"Wrote {json_path}")
    print(f"Wrote {md_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
