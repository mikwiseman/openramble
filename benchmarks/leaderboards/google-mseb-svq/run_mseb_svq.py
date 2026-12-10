#!/usr/bin/env python3
"""Run OpenRamble on Google SVQ and emit exact Google MSEB JSONL submission files.

Generates:
  <out_dir>/<model_slug>/model.json
  <out_dir>/<model_slug>/SVQEnUsSpeechTranscription.jsonl
  <out_dir>/<model_slug>/SVQRuRuSpeechTranscription.jsonl

Metrics match google-research/mseb's `TranscriptionEvaluator`:
  - Whisper EnglishTextNormalizer for `en_us`, BasicTextNormalizer for `ru_ru`.
  - Weighted-average WER and weighted standard deviation (weighted by reference words).
  - Unweighted SER (share of utterances with >0 word errors) and std.
  - Five JSONL records per locale: overall (`speech_transcription`) plus
    `clean`, `media_noise`, `traffic_noise`, and `background_speech`.

Example:
    uv run --with jiwer==4.0.0 --with whisper-normalizer==1.0.1 --with numpy \\
        python3 benchmarks/leaderboards/google-mseb-svq/run_mseb_svq.py \\
        --model ~/.openramble/voice/hf-publish/gguf/openramble-voice-v3/openramble-voice-v3-Q4_K_M.gguf \\
        --model-slug openramble-voice-v3-q4km --limit 10 --out-dir /tmp/mseb-smoke
"""
from __future__ import annotations

import argparse
import json
import math
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO_ROOT / "benchmarks/pause-leak"))
import reproduce  # noqa: E402

DEFAULT_SVQ_INPUTS = Path.home() / ".openramble/voice/boards/svq/inputs.json"
CONDITIONS = ("clean", "media_noise", "traffic_noise", "background_speech")
LOCALE_TASKS = {
    "en_us": ("en", "en-US", "SVQEnUsSpeechTranscription"),
    "ru_ru": ("ru", "ru-RU", "SVQRuRuSpeechTranscription"),
}


def load_normalizers():
    try:
        from whisper_normalizer.basic import BasicTextNormalizer
        from whisper_normalizer.english import EnglishTextNormalizer
    except ImportError as exc:
        raise SystemExit(
            "whisper-normalizer is required for exact Google MSEB scoring.\n"
            "Run with:\n"
            "  uv run --with jiwer==4.0.0 --with whisper-normalizer==1.0.1 --with numpy "
            "python3 benchmarks/leaderboards/google-mseb-svq/run_mseb_svq.py ..."
        ) from exc
    return {"en_us": EnglishTextNormalizer(), "ru_ru": BasicTextNormalizer()}


def weighted_mean_and_std(pairs: list[tuple[float, float]]) -> tuple[float, float]:
    """Compute weighted average and weighted std matching mseb.evaluator.compute_weighted_average_and_std.

    Each element is (numerator, weight), where per-item rate is numerator / weight
    (e.g., (word_error_count, ref_word_count) for WER, or (is_error, 1.0) for SER).
    """
    valid = [(num, w) for num, w in pairs if w > 0.0]
    if not valid:
        return 0.0, 0.0
    total_w = sum(w for _, w in valid)
    mean = sum(num for num, _ in valid) / total_w
    var = sum(w * ((num / w) - mean) ** 2 for num, w in valid) / total_w
    return float(mean), float(math.sqrt(max(0.0, var)))


def score_utterances(rows: list[dict], texts: dict[str, str], normalizer) -> dict:
    try:
        import jiwer
    except ImportError as exc:
        raise SystemExit(
            "jiwer==4.0.0 is required. Run through `uv run --with jiwer==4.0.0 --with whisper-normalizer==1.0.1 --with numpy`."
        ) from exc

    wer_items: list[tuple[float, float]] = []
    ser_items: list[tuple[float, float]] = []
    no_res_items: list[tuple[float, float]] = []
    total_ref_words = 0

    for row in rows:
        truth_norm = normalizer(row["reference"])
        if not truth_norm.strip():
            continue
        hyp_raw = texts.get(row["id"])
        if hyp_raw is None:
            no_res_items.append((1.0, 1.0))
            hyp_norm = ""
        else:
            no_res_items.append((0.0, 1.0))
            hyp_norm = normalizer(hyp_raw)
        out = jiwer.process_words(truth_norm, hyp_norm)
        err = float(out.substitutions + out.deletions + out.insertions)
        ref_w = float(out.hits + out.substitutions + out.deletions)
        total_ref_words += int(ref_w)
        wer_items.append((err, ref_w))
        ser_items.append((1.0 if err > 0.0 else 0.0, 1.0))

    wer_val, wer_std = weighted_mean_and_std(wer_items)
    ser_val, ser_std = weighted_mean_and_std(ser_items)
    nr_val, nr_std = weighted_mean_and_std(no_res_items)
    return {
        "wer": wer_val,
        "wer_std": wer_std,
        "ser": ser_val,
        "ser_std": ser_std,
        "no_result_rate": nr_val,
        "no_result_std": nr_std,
        "utterance_count": float(len(wer_items)),
        "word_count": float(total_ref_words),
    }


def make_mseb_record(
    *,
    encoder_name: str,
    base_model: str,
    url: str,
    task_name: str,
    eval_lang: str,
    sub_task_name: str,
    stats: dict,
    tags: list[str],
) -> dict:
    return {
        "name": encoder_name,
        "sub_task_name": sub_task_name,
        "task_metadata": {
            "name": task_name,
            "description": "Speech transcription task.",
            "reference": "TODO",
            "type": "SpeechTranscription",
            "category": "speech",
            "main_score": "WER",
            "revision": "1.0.0",
            "dataset": {
                "path": "https://huggingface.co/datasets/google/svq",
                "revision": "1.0.0",
                "documentation_file": None,
                "name": "SVQ",
            },
            "scores": [
                {
                    "metric": "WER",
                    "description": "Word Error Rate",
                    "value": 0.0,
                    "min": 0,
                    "max": float("inf"),
                    "std": None,
                },
                {
                    "metric": "SER",
                    "description": "Sentence Error Rate",
                    "value": 0.0,
                    "min": 0,
                    "max": float("inf"),
                    "std": None,
                },
            ],
            "eval_splits": ["test"],
            "eval_langs": [eval_lang],
            "domains": ["speech"],
            "task_subtypes": ["transcription"],
            "documentation_file": None,
            "dataset_documentation_file": None,
        },
        "scores": [
            {
                "metric": "WER",
                "description": "Word Error Rate",
                "value": stats["wer"],
                "min": 0,
                "max": float("inf"),
                "std": stats["wer_std"],
            },
            {
                "metric": "SER",
                "description": "Sentence Error Rate",
                "value": stats["ser"],
                "min": 0,
                "max": float("inf"),
                "std": stats["ser_std"],
            },
            {
                "metric": "NoResultRate",
                "description": "No result rate, for example, the server failed to return a result.",
                "value": stats["no_result_rate"],
                "min": 0,
                "max": 1,
                "std": stats["no_result_std"],
            },
            {
                "metric": "UtteranceCount",
                "description": "Number of utterances scored.",
                "value": stats["utterance_count"],
                "min": 0,
                "max": float("inf"),
                "std": None,
            },
            {
                "metric": "WordCount",
                "description": "Number of words in reference transcripts.",
                "value": stats["word_count"],
                "min": 0,
                "max": float("inf"),
                "std": None,
            },
            {
                "metric": "mean_encoding_size_bytes",
                "description": "Mean encoding size in bytes.",
                "value": 8.0,
                "min": 0,
                "max": float("inf"),
                "std": None,
            },
            {
                "metric": "flops",
                "description": "Flops used to encode.",
                "value": 0.0,
                "min": 0,
                "max": float("inf"),
                "std": None,
            },
        ],
        "url": url,
        "base_model": base_model,
        "tags": tags,
    }


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    src = parser.add_mutually_exclusive_group(required=True)
    src.add_argument("--model", type=Path, help="GGUF model path to run with ore-cli.")
    src.add_argument(
        "--from-dir",
        type=Path,
        help="Folder containing cached `<lang>_<condition>.jsonl` transcript files.",
    )
    parser.add_argument("--model-slug", required=True, help="Directory slug under results/ (e.g. openramble-voice-v4).")
    parser.add_argument("--model-name", help="Display name in model.json (defaults to --model-slug).")
    parser.add_argument(
        "--model-url",
        default="https://huggingface.co/mikwiseman/openramble-voice-v3-gguf",
        help="Public model card URL for model.json.",
    )
    parser.add_argument("--org", default="OpenRamble (WaiWai)", help="Organization name in model.json.")
    parser.add_argument(
        "--architecture",
        default="FastConformer-TDT",
        help="Architecture display string in model.json.",
    )
    parser.add_argument("--params", default="0.6B", help="Parameter count string in model.json.")
    parser.add_argument("--svq-inputs", type=Path, default=DEFAULT_SVQ_INPUTS, help="Path to SVQ inputs.json.")
    parser.add_argument("--ore-cli", type=Path, help="Path to ore-cli binary (auto-discovered if omitted).")
    parser.add_argument("--threads", type=int, default=0, help="CPU threads for ore-cli.")
    parser.add_argument(
        "--limit",
        type=int,
        default=0,
        help="Smoke-test limit per locale per condition (0 runs the full official SVQ set).",
    )
    parser.add_argument("--out-dir", type=Path, default=Path("results/mseb"), help="Root results directory.")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    svq_path = args.svq_inputs.expanduser().resolve()
    if not svq_path.is_file():
        raise SystemExit(
            f"SVQ inputs not found at {svq_path}. Build it first with research/voice-2026-11/boards/svq.py build."
        )
    svq_inputs = json.loads(svq_path.read_text(encoding="utf-8"))
    normalizers = load_normalizers()

    out_root = args.out_dir.expanduser().resolve()
    model_dir = out_root / args.model_slug
    model_dir.mkdir(parents=True, exist_ok=True)
    transcript_dir = out_root / "_transcripts" / args.model_slug

    ore_cli = reproduce.find_ore_cli(args.ore_cli) if args.model is not None else None
    model_path = args.model.expanduser().resolve() if args.model is not None else None
    if model_path is not None and not model_path.is_file():
        raise SystemExit(f"Model file not found: {model_path}")

    display_name = args.model_name or args.model_slug
    model_meta = {
        "name": display_name,
        "url": args.model_url,
        "org": args.org,
        "architecture": args.architecture,
        "params": args.params,
        "model_type": "ASR",
        "open_weights": True,
    }
    (model_dir / "model.json").write_text(
        json.dumps(model_meta, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    encoder_name = args.model_slug.replace("-", "_")
    tags = ["smoke"] if args.limit else []

    for locale, (lang, bcp47, task_name) in LOCALE_TASKS.items():
        all_rows: list[dict] = []
        all_texts: dict[str, str] = {}
        cond_rows_map: dict[str, list[dict]] = {}

        for cond in CONDITIONS:
            suite_key = f"{lang}_{cond}"
            if suite_key not in svq_inputs:
                raise SystemExit(f"Missing suite {suite_key!r} in {svq_path}")
            rows = [r for r in svq_inputs[suite_key] if r.get("locale") == locale]
            if args.limit:
                rows = rows[: args.limit]
            cond_rows_map[cond] = rows

            if model_path is not None:
                t_path = transcript_dir / f"{locale}_{cond}.jsonl"
                print(f"[mseb-svq] {locale}/{cond}: {len(rows)} clips ...", flush=True)
                reproduce.run_ore_condition(ore_cli, model_path, rows, t_path, args.threads)
            else:
                # Support either <locale>_<cond>.jsonl or <lang>_<cond>.jsonl in --from-dir.
                cand_a = args.from_dir.expanduser() / f"{locale}_{cond}.jsonl"
                cand_b = args.from_dir.expanduser() / f"{lang}_{cond}.jsonl"
                t_path = cand_a if cand_a.is_file() else cand_b
                if not t_path.is_file():
                    raise SystemExit(f"Missing transcript file {cand_a} or {cand_b}")

            texts = {
                json.loads(ln)["id"]: json.loads(ln).get("text", "")
                for ln in t_path.read_text(encoding="utf-8").splitlines()
                if ln.strip()
            }
            all_rows.extend(rows)
            all_texts.update(texts)

        records = []
        overall_stats = score_utterances(all_rows, all_texts, normalizers[locale])
        records.append(
            make_mseb_record(
                encoder_name=encoder_name,
                base_model=args.model_slug,
                url=args.model_url,
                task_name=task_name,
                eval_lang=bcp47,
                sub_task_name="speech_transcription",
                stats=overall_stats,
                tags=tags,
            )
        )
        for cond in CONDITIONS:
            c_stats = score_utterances(cond_rows_map[cond], all_texts, normalizers[locale])
            records.append(
                make_mseb_record(
                    encoder_name=encoder_name,
                    base_model=args.model_slug,
                    url=args.model_url,
                    task_name=task_name,
                    eval_lang=bcp47,
                    sub_task_name=f"speech_transcription:{cond}",
                    stats=c_stats,
                    tags=tags,
                )
            )

        out_jsonl = model_dir / f"{task_name}.jsonl"
        with out_jsonl.open("w", encoding="utf-8") as sink:
            for rec in records:
                sink.write(json.dumps(rec, ensure_ascii=False, allow_nan=True) + "\n")

        print(f"Wrote {out_jsonl}:")
        for rec in records:
            wer_v = next(s["value"] for s in rec["scores"] if s["metric"] == "WER")
            ser_v = next(s["value"] for s in rec["scores"] if s["metric"] == "SER")
            utts = int(next(s["value"] for s in rec["scores"] if s["metric"] == "UtteranceCount"))
            print(f"  {rec['sub_task_name']:40s}  WER {wer_v * 100:6.2f}%  SER {ser_v * 100:6.2f}%  ({utts} utts)")

    print(f"Wrote {model_dir / 'model.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
