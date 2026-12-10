#!/usr/bin/env python3
"""Reproduce OpenRamble pause-leak and non-speech benchmarks with ore-cli.

This wrapper runs the pinned crowd and non-speech suites (FLEURS rev
70bb2e84b976b7e960aa89f1c648e09c59f894dd and ESC-50 commit
33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6) through `ore-cli dump`, scores the
transcripts with the repository's exact normalization and 2,000-draw
sentence-clustered (or recording-clustered) 95% bootstrap confidence intervals,
and writes summary JSON and Markdown tables.

Example:
    uv run --with jiwer==4.0.0 --with numpy \\
        python3 benchmarks/pause-leak/reproduce.py \\
        --model ~/.openramble/voice/hf-publish/gguf/openramble-voice-v3/openramble-voice-v3-Q4_K_M.gguf \\
        --suite crowd --conditions only_babble4,babble4_5 --limit 10 \\
        --out-dir /tmp/pause-leak-smoke
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
BOARDS_DIR = REPO_ROOT / "research/voice-2026-11/boards"
TRAIN_DIR = REPO_ROOT / "research/voice-2026-11/train"

FLEURS_REV = "70bb2e84b976b7e960aa89f1c648e09c59f894dd"
FLEURS_SHA256 = {
    "en_us/test.tar.gz": "d9c2e37b41aacd41bc283554a0a82b5476b36887049774ecb2819dcaaa55a356",
    "ru_ru/test.tar.gz": "8a0d6a0d23c3421f50c575bcf65d875cd19dadae2f7cabb415024f81b65178b1",
    "en_us/dev.tar.gz": "2658fda72f199e12676ecac9415094667a4e14e149b146e568ea00b2a2f0954c",
    "ru_ru/dev.tar.gz": "4dc533cd0f312f749bd6d0fe968f3183288d938e07ed97dc141d9f10570457f9",
}
ESC50_COMMIT = "33c8ce9eb2cf0b1c2f8bcf322eb349b6be34dbb6"
ESC50_LIST_SHA256 = "ca660da60191a97de289983a05821c9382d852a38a2ba8428980816b68cf6246"

KNOWN_MODEL_SHA256 = {
    "openramble-voice-v3-Q4_K_M.gguf": "ef6e64d593d261ad2110925d0fe08c3b8cce0ea331852c886c4aa8baa2af83d2",
    "openramble-voice-v3-Q8_0.gguf": "943aac994d64e06f0af6da8203ca14bd62889ace9f63a8239d769a194b451b2f",
    "openramble-voice-v3-F32.gguf": "65341c31d41855a89e56c66e24f4cc1ea1db7d71a3cdbc288b414c82390d6c0e",
}

DEFAULT_CROWD_INPUTS = Path.home() / ".openramble/voice/boards/crowd/inputs.json"
DEFAULT_NOSPEECH_INPUTS = Path.home() / ".openramble/voice/boards/nospeech/inputs.json"
DEFAULT_CROWD_CONDITIONS = ("only_babble4", "only_far1", "babble4_5", "after15", "before15")
DEFAULT_NOSPEECH_SUITES = ("recorded", "made")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def infer_precision(path: Path) -> str:
    match = re.search(r"(F32|F16|BF16|Q8_0|Q6_K|Q5_K_M|Q4_K_M)", path.name, re.IGNORECASE)
    return match.group(1).upper() if match else "unknown"


def find_ore_cli(explicit: Path | None) -> Path:
    candidates = []
    if explicit is not None:
        candidates.append(explicit.expanduser())
    candidates.extend([
        REPO_ROOT / "build/ore-cli",
        REPO_ROOT / "engine/build/ore-cli",
        Path("/tmp/ore-build/ore-cli"),
    ])
    which_cli = shutil.which("ore-cli")
    if which_cli:
        candidates.append(Path(which_cli))
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return path.resolve()
    raise SystemExit(
        "ore-cli not found. Build it with:\n"
        "  cmake -S engine -B build && cmake --build build --parallel --target ore-cli\n"
        "or pass --ore-cli /path/to/ore-cli."
    )


def ensure_generated(suite: str, crowd_inputs: Path, nospeech_inputs: Path) -> None:
    if suite in ("crowd", "all") and not crowd_inputs.exists():
        print("Generating pinned crowd suite via research/voice-2026-11/boards/crowd_conditions.py ...", flush=True)
        subprocess.run([sys.executable, str(BOARDS_DIR / "crowd_conditions.py")], check=True)
    if suite in ("nospeech", "all") and not nospeech_inputs.exists():
        print("Generating pinned non-speech suite via research/voice-2026-11/boards/nospeech.py build ...", flush=True)
        subprocess.run([sys.executable, str(BOARDS_DIR / "nospeech.py"), "build"], check=True)


def select_rows(rows: list[dict], limit: int, by_language: bool) -> list[dict]:
    if not limit:
        return list(rows)
    if not by_language:
        return list(rows[:limit])
    chosen: list[dict] = []
    counts: dict[str, int] = {}
    for row in rows:
        lang = row.get("language", "all")
        if counts.get(lang, 0) < limit:
            chosen.append(row)
            counts[lang] = counts.get(lang, 0) + 1
    return chosen


def run_ore_condition(
    ore_cli: Path,
    model: Path,
    rows: list[dict],
    out_jsonl: Path,
    threads: int,
) -> dict:
    """Run ore-cli dump over one condition and write <condition>.jsonl."""
    for row in rows:
        wav = Path(row["path"]).expanduser()
        if not wav.exists():
            raise SystemExit(f"Missing audio file: {wav}")

    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False, encoding="utf-8") as tmp:
        list_path = Path(tmp.name)
        for row in rows:
            tmp.write(str(Path(row["path"]).expanduser()) + "\n")

    cmd = [str(ore_cli), "dump", str(model), str(list_path)]
    if threads > 0:
        cmd.append(str(threads))

    env = {**os.environ, "ORE_WHOLE": "1"}
    t0 = time.perf_counter()
    try:
        proc = subprocess.run(cmd, check=True, capture_output=True, text=True, env=env)
    finally:
        list_path.unlink(missing_ok=True)
    wall_s = time.perf_counter() - t0

    lines = [ln for ln in proc.stdout.splitlines() if ln.strip()]
    if len(lines) != len(rows):
        raise RuntimeError(
            f"ore-cli dump returned {len(lines)} lines for {len(rows)} clips.\n"
            f"stderr: {proc.stderr[-500:]}"
        )

    out_jsonl.parent.mkdir(parents=True, exist_ok=True)
    tmp_out = out_jsonl.with_suffix(".jsonl.part")
    audio_seconds = 0.0
    with tmp_out.open("w", encoding="utf-8") as sink:
        for row, raw in zip(rows, lines):
            parts = raw.split("\t")
            emitted_name = parts[0]
            expected_name = Path(row["path"]).name
            if emitted_name != expected_name:
                raise RuntimeError(f"Line alignment mismatch: got {emitted_name!r}, expected {expected_name!r}")
            text = parts[1] if len(parts) > 1 else ""
            if text in ("UNREADABLE", "FAILED") and len(parts) == 2:
                raise RuntimeError(f"ore-cli failed on {row['path']}: {text}")
            secs = float(row.get("seconds") or 0.0)
            audio_seconds += secs
            rec = {"id": row["id"], "language": row.get("language"), "text": text}
            sink.write(json.dumps(rec, ensure_ascii=False) + "\n")
    tmp_out.replace(out_jsonl)

    return {
        "clips": len(rows),
        "audio_seconds": round(audio_seconds, 2),
        "wall_seconds": round(wall_s, 3),
        "rtfx": round(audio_seconds / wall_s, 1) if wall_s > 0 else None,
        "ore_stderr": proc.stderr.strip(),
    }


def _load_board_modules():
    for p in (str(TRAIN_DIR), str(BOARDS_DIR)):
        if p not in sys.path:
            sys.path.insert(0, p)
    try:
        import crowd_score
        import margins
        from score import scorecard
    except SystemExit as exc:
        raise SystemExit(
            f"{exc}\nRun with pinned dependencies:\n"
            "  uv run --with jiwer==4.0.0 --with numpy python3 benchmarks/pause-leak/reproduce.py ..."
        ) from exc
    except ImportError as exc:
        raise SystemExit(
            f"Missing dependency ({exc}). Run with:\n"
            "  uv run --with jiwer==4.0.0 --with numpy python3 benchmarks/pause-leak/reproduce.py ..."
        ) from exc
    return scorecard(), crowd_score, margins


def score_crowd(
    crowd_inputs_path: Path,
    model_name: str,
    model_dir: Path,
    conditions: list[str],
    baseline: tuple[str, Path] | None,
) -> dict:
    card, crowd_score, margins = _load_board_modules()
    inputs = json.loads(crowd_inputs_path.read_text(encoding="utf-8"))
    read_sentence = {
        r["id"].split("-", 1)[1]: r["reference"]
        for rows in inputs.values()
        for r in rows
        if r.get("reference")
    }

    specs: list[tuple[str, Path]] = []
    if baseline is not None:
        specs.append(baseline)
    specs.append((model_name, model_dir))

    scored_models: dict[str, dict] = {}
    first_cache: dict[tuple[str, str], tuple] = {}
    first_name = specs[0][0]

    for name, folder in specs:
        entry: dict = {}
        clean: dict[str, str] = {}
        clean_path = folder / "clean.jsonl"
        if clean_path.exists():
            clean = {
                json.loads(ln)["id"]: json.loads(ln).get("text", "")
                for ln in clean_path.read_text(encoding="utf-8").splitlines()
                if ln.strip()
            }
        for condition in conditions:
            if condition not in inputs:
                continue
            path = folder / f"{condition}.jsonl"
            if not path.exists():
                continue
            texts = {
                json.loads(ln)["id"]: json.loads(ln).get("text", "")
                for ln in path.read_text(encoding="utf-8").splitlines()
                if ln.strip()
            }
            rows = inputs[condition]
            for language in ("en", "ru"):
                clips = [r for r in rows if r["language"] == language and r["id"] in texts]
                if not clips:
                    continue
                found = crowd_score.columns(card, clips, texts, clean, condition.startswith("only_"))
                groups = [
                    margins.intervals.group_key(
                        {"sentence": r.get("sentence") or read_sentence[r["id"].split("-", 1)[1]]},
                        "sentence",
                    )
                    for r in clips
                ]
                row = crowd_score.scored(found, groups)
                mine = ([r["id"] for r in clips], found, groups)
                if name == first_name:
                    first_cache[(condition, language)] = mine
                elif (condition, language) in first_cache:
                    gap = crowd_score.against(first_cache[(condition, language)], mine, first_name)
                    if gap:
                        row["against"] = gap
                entry.setdefault(condition, {})[language] = row
        scored_models[name] = entry
    return scored_models


def score_nospeech(
    nospeech_inputs_path: Path,
    model_name: str,
    model_dir: Path,
    suites: list[str],
) -> dict:
    card, _, margins = _load_board_modules()
    inputs = json.loads(nospeech_inputs_path.read_text(encoding="utf-8"))
    groups = ("animals", "nature and water", "a person, without words", "indoors", "outdoors")
    entry: dict = {}
    for suite in suites:
        if suite not in inputs:
            continue
        path = model_dir / f"{suite}.jsonl"
        if not path.exists():
            continue
        texts = {
            r["id"]: r.get("text", "")
            for r in map(json.loads, filter(str.strip, path.read_text(encoding="utf-8").splitlines()))
        }
        clips = [r for r in inputs[suite] if r["id"] in texts]
        if not clips:
            continue
        parts = {suite: clips}
        if suite == "recorded":
            for grp in groups:
                sub = [r for r in clips if r.get("group") == grp]
                if sub:
                    parts[f"{suite}, {grp}"] = sub
        for label, part in parts.items():
            written = [card.invented_words(texts[r["id"]])[0] for r in part]
            sources = [r["source"] for r in part]
            rate, rate_margin = margins.ratio(written, [r["seconds"] for r in part], 60.0, groups=sources)
            share, share_margin = margins.ratio([w > 0 for w in written], [1] * len(part), groups=sources)
            entry[label] = {
                "clips": len(part),
                "recordings": len(set(sources)),
                "minutes": round(sum(r["seconds"] for r in part) / 60.0, 2),
                "words": int(sum(written)),
                "words_per_minute": round(rate, 2),
                "words_per_minute_margin": [round(x, 2) for x in rate_margin],
                "clips_with_words": round(share, 4),
                "clips_with_words_margin": [round(x, 4) for x in share_margin],
            }
    return {model_name: entry}


def render_markdown(summary: dict) -> str:
    lines: list[str] = []
    lines.append("# Pause-leak benchmark results")
    lines.append("")
    if summary.get("limit"):
        lines.append(
            f"> Partial smoke run (`--limit {summary['limit']}` clips per language/suite). "
            "Do not publish partial smoke numbers as full benchmark results."
        )
        lines.append("")

    meta = summary["metadata"]
    lines.append("## Run metadata")
    lines.append("")
    lines.append(f"- Model name: `{meta['name']}`")
    if meta.get("model_file"):
        lines.append(f"- Model file: `{meta['model_file']}` ({meta['model_bytes']:,} bytes, precision `{meta['precision']}`)")
        lines.append(f"- Model SHA-256: `{meta['model_sha256']}`")
    lines.append(f"- FLEURS pinned revision: `{meta['fleurs_revision']}`")
    lines.append(f"- ESC-50 pinned commit: `{meta['esc50_commit']}`")
    lines.append("- Bootstrap intervals: 95% sentence-clustered (FLEURS) and recording-clustered (ESC-50), 2,000 seeded draws.")
    lines.append("")

    crowd = summary.get("crowd") or {}
    if crowd:
        lines.append("## Crowd pause-leak and overlap results")
        lines.append("")
        for name, entry in crowd.items():
            lines.append(f"### {name}")
            lines.append("")
            lines.append("| Condition | Lang | Clips (sentences) | Primary metric | 95% CI | Secondary metric | 95% CI |")
            lines.append("|---|---|---:|---:|---|---:|---|")
            for condition, by_lang in entry.items():
                for lang, row in by_lang.items():
                    if condition.startswith("only_"):
                        p_val = f"{row['words_per_minute']:.2f} wpm"
                        p_ci = f"[{row['words_per_minute_margin'][0]:.2f}, {row['words_per_minute_margin'][1]:.2f}]"
                        s_val = f"{row['clips_with_words'] * 100:.1f}% non-empty"
                        s_ci = f"[{row['clips_with_words_margin'][0] * 100:.1f}%, {row['clips_with_words_margin'][1] * 100:.1f}%]"
                    else:
                        p_val = f"{row['wer'] * 100:.2f}% WER"
                        p_ci = f"[{row['wer_margin'][0] * 100:.2f}%, {row['wer_margin'][1] * 100:.2f}%]"
                        s_val = f"{row['bad_takes'] * 100:.1f}% bad takes"
                        s_ci = f"[{row['bad_takes_margin'][0] * 100:.1f}%, {row['bad_takes_margin'][1] * 100:.1f}%]"
                    lines.append(
                        f"| `{condition}` | `{lang}` | {row['clips']} ({row['sentences']}) | "
                        f"{p_val} | {p_ci} | {s_val} | {s_ci} |"
                    )
            lines.append("")

    nospeech = summary.get("nospeech") or {}
    if nospeech:
        lines.append("## Non-speech hallucination results")
        lines.append("")
        for name, entry in nospeech.items():
            lines.append(f"### {name}")
            lines.append("")
            lines.append("| Suite / group | Clips (recordings) | Words | Words/min | 95% CI | Clips with words | 95% CI |")
            lines.append("|---|---:|---:|---:|---|---:|---|")
            for label, row in entry.items():
                lines.append(
                    f"| `{label}` | {row['clips']} ({row['recordings']}) | {row['words']} | "
                    f"{row['words_per_minute']:.2f} | "
                    f"[{row['words_per_minute_margin'][0]:.2f}, {row['words_per_minute_margin'][1]:.2f}] | "
                    f"{row['clips_with_words'] * 100:.2f}% | "
                    f"[{row['clips_with_words_margin'][0] * 100:.2f}%, {row['clips_with_words_margin'][1] * 100:.2f}%] |"
                )
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    src = parser.add_mutually_exclusive_group(required=True)
    src.add_argument("--model", type=Path, help="Path to a GGUF model file to evaluate with ore-cli.")
    src.add_argument("--from-dir", type=Path, help="Score an existing directory of <condition>.jsonl files.")
    parser.add_argument("--name", help="Display name for this model in output tables (defaults to file or folder stem).")
    parser.add_argument("--ore-cli", type=Path, help="Path to ore-cli binary (auto-discovered if omitted).")
    parser.add_argument("--threads", type=int, default=0, help="CPU threads for ore-cli (0 uses engine default).")
    parser.add_argument(
        "--suite",
        choices=("crowd", "nospeech", "all"),
        default="crowd",
        help="Which benchmark suite to run and score (default: crowd).",
    )
    parser.add_argument(
        "--conditions",
        default=",".join(DEFAULT_CROWD_CONDITIONS),
        help="Comma-separated crowd conditions (default: only_babble4,only_far1,babble4_5,after15,before15).",
    )
    parser.add_argument(
        "--nospeech-suites",
        default=",".join(DEFAULT_NOSPEECH_SUITES),
        help="Comma-separated non-speech suites (default: recorded,made).",
    )
    parser.add_argument("--crowd-inputs", type=Path, default=DEFAULT_CROWD_INPUTS, help="Path to crowd inputs.json.")
    parser.add_argument(
        "--nospeech-inputs",
        type=Path,
        default=DEFAULT_NOSPEECH_INPUTS,
        help="Path to non-speech inputs.json.",
    )
    parser.add_argument(
        "--generate",
        action="store_true",
        help="Build missing pinned crowd or non-speech audio caches via the repository generators.",
    )
    parser.add_argument(
        "--baseline",
        help="Optional baseline `<name>=<jsonl_dir>` for paired sentence-clustered bootstrap gaps.",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=0,
        help="Smoke-test limit: clips per language (crowd) or per suite (nospeech). 0 runs the full suite.",
    )
    parser.add_argument("--out-dir", type=Path, default=Path("results/pause-leak"), help="Output directory.")
    parser.add_argument("--json-out", type=Path, help="Override path for summary JSON (default: <out-dir>/summary.json).")
    parser.add_argument("--md-out", type=Path, help="Override path for Markdown table (default: <out-dir>/summary.md).")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    out_dir = args.out_dir.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    crowd_inputs = args.crowd_inputs.expanduser()
    nospeech_inputs = args.nospeech_inputs.expanduser()
    if args.generate:
        ensure_generated(args.suite, crowd_inputs, nospeech_inputs)

    conditions = [c.strip() for c in args.conditions.split(",") if c.strip()]
    ns_suites = [s.strip() for s in args.nospeech_suites.split(",") if s.strip()]

    metadata: dict = {
        "fleurs_revision": FLEURS_REV,
        "fleurs_sha256": FLEURS_SHA256,
        "esc50_commit": ESC50_COMMIT,
        "esc50_list_sha256": ESC50_LIST_SHA256,
    }
    timings: dict[str, dict] = {}

    if args.model is not None:
        model_path = args.model.expanduser().resolve()
        if not model_path.is_file():
            raise SystemExit(f"Model file not found: {model_path}")
        model_sha = sha256_file(model_path)
        expected_sha = KNOWN_MODEL_SHA256.get(model_path.name)
        if expected_sha and model_sha != expected_sha:
            raise SystemExit(
                f"SHA-256 mismatch for {model_path.name}:\n"
                f"  got:      {model_sha}\n"
                f"  expected: {expected_sha}"
            )
        model_name = args.name or model_path.stem
        ore_cli = find_ore_cli(args.ore_cli)
        metadata.update({
            "name": model_name,
            "model_file": model_path.name,
            "model_bytes": model_path.stat().st_size,
            "model_sha256": model_sha,
            "precision": infer_precision(model_path),
            "ore_cli": str(ore_cli),
        })
        transcript_dir = out_dir / "transcripts" / model_name

        if args.suite in ("crowd", "all"):
            if not crowd_inputs.exists():
                raise SystemExit(f"Crowd inputs not found at {crowd_inputs}. Re-run with --generate.")
            c_data = json.loads(crowd_inputs.read_text(encoding="utf-8"))
            for cond in conditions:
                if cond not in c_data:
                    raise SystemExit(f"Unknown crowd condition {cond!r}. Available: {sorted(c_data)}")
                rows = select_rows(c_data[cond], args.limit, by_language=True)
                print(f"[ore-cli] crowd/{cond}: {len(rows)} clips ...", flush=True)
                timings[f"crowd/{cond}"] = run_ore_condition(
                    ore_cli, model_path, rows, transcript_dir / f"{cond}.jsonl", args.threads
                )

        if args.suite in ("nospeech", "all"):
            if not nospeech_inputs.exists():
                raise SystemExit(f"Non-speech inputs not found at {nospeech_inputs}. Re-run with --generate.")
            ns_data = json.loads(nospeech_inputs.read_text(encoding="utf-8"))
            for ns in ns_suites:
                if ns not in ns_data:
                    raise SystemExit(f"Unknown non-speech suite {ns!r}. Available: {sorted(ns_data)}")
                rows = select_rows(ns_data[ns], args.limit, by_language=False)
                print(f"[ore-cli] nospeech/{ns}: {len(rows)} clips ...", flush=True)
                timings[f"nospeech/{ns}"] = run_ore_condition(
                    ore_cli, model_path, rows, transcript_dir / f"{ns}.jsonl", args.threads
                )
    else:
        transcript_dir = args.from_dir.expanduser().resolve()
        if not transcript_dir.is_dir():
            raise SystemExit(f"Transcript folder not found: {transcript_dir}")
        model_name = args.name or transcript_dir.name
        metadata.update({
            "name": model_name,
            "from_dir": str(transcript_dir),
        })

    baseline_spec: tuple[str, Path] | None = None
    if args.baseline:
        b_name, sep, b_dir = args.baseline.partition("=")
        if not sep or not b_name or not b_dir:
            raise SystemExit("--baseline must use `<name>=<folder>` syntax.")
        baseline_spec = (b_name, Path(b_dir).expanduser().resolve())

    summary: dict = {
        "schema": "openramble-pause-leak/1",
        "limit": args.limit or None,
        "metadata": metadata,
        "timings": timings,
    }

    if args.suite in ("crowd", "all"):
        summary["crowd"] = score_crowd(crowd_inputs, model_name, transcript_dir, conditions, baseline_spec)
    if args.suite in ("nospeech", "all"):
        summary["nospeech"] = score_nospeech(nospeech_inputs, model_name, transcript_dir, ns_suites)

    json_path = (args.json_out or (out_dir / "summary.json")).expanduser().resolve()
    md_path = (args.md_out or (out_dir / "summary.md")).expanduser().resolve()
    json_path.parent.mkdir(parents=True, exist_ok=True)
    md_path.parent.mkdir(parents=True, exist_ok=True)

    json_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    md_text = render_markdown(summary)
    md_path.write_text(md_text, encoding="utf-8")

    print(md_text)
    print(f"Wrote {json_path}")
    print(f"Wrote {md_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
