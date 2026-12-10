#!/usr/bin/env python3
"""Local schema validator mirroring google-research/mseb's validate_results.py.

Checks every requirement enforced by Google's MSEB leaderboard Space before you
open a pull request:
  1. No symlinks or escaping paths under --results-dir.
  2. Required `model.json` fields: name, safe http(s) url, org, architecture,
     params, model_type in {LLM, Embedding, ASR-AST, ASR}, open_weights bool,
     no unsafe Markdown/HTML/control characters.
  3. No Debug/Compact non-full JSONL files unless --allow-non-full is passed.
  4. Every JSONL line parses cleanly and contains non-empty name, sub_task_name,
     task_metadata.{name,type,main_score}, non-empty scores list with primary
     metric present, finite numeric score values, and NoResultRate == 0.0 under
     strict mode.
  5. Verifies both SVQEnUsSpeechTranscription.jsonl and
     SVQRuRuSpeechTranscription.jsonl contain all five expected sub-tasks
     (overall + clean, media_noise, traffic_noise, background_speech).

Usage:
    python3 benchmarks/leaderboards/google-mseb-svq/validate_mseb_schema.py \\
        --results-dir /tmp/mseb-smoke --model openramble-voice-v3-smoke
"""
from __future__ import annotations

import argparse
import json
import math
import pathlib
import sys
from typing import Mapping
from urllib import parse as urllib_parse

MODEL_TYPE_OPTIONS = ("LLM", "Embedding", "ASR-AST", "ASR")
ERROR_RATE_METRICS = frozenset({"NoResultRate", "MissingResultRate", "InvalidResultRate"})
NON_FULL_FILE_SUFFIXES = ("debug.jsonl", "compact.jsonl")
NON_FULL_TASK_SUFFIXES = ("debug", "compact")
UNSAFE_URL_CHARS = frozenset("\"'<>`\\()")
UNSAFE_DISPLAY_CHARS = frozenset("<>[]`\\")
EXPECTED_SVQ_FILES = {
    "SVQEnUsSpeechTranscription.jsonl": ("SVQEnUsSpeechTranscription", "en-US"),
    "SVQRuRuSpeechTranscription.jsonl": ("SVQRuRuSpeechTranscription", "ru-RU"),
}
EXPECTED_SUBTASKS = (
    "speech_transcription",
    "speech_transcription:clean",
    "speech_transcription:media_noise",
    "speech_transcription:traffic_noise",
    "speech_transcription:background_speech",
)


def is_non_empty_str(val: object) -> bool:
    return isinstance(val, str) and bool(val.strip())


def is_finite_number(val: object) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool) and math.isfinite(float(val))


def has_unsafe_display_chars(val: str) -> bool:
    return any(ord(ch) < 0x20 or ord(ch) == 0x7F or ch in UNSAFE_DISPLAY_CHARS for ch in val)


def is_valid_http_url(url: str) -> bool:
    if not url or any(ch.isspace() or ord(ch) < 0x20 or ord(ch) == 0x7F or ch in UNSAFE_URL_CHARS for ch in url):
        return False
    try:
        parsed = urllib_parse.urlsplit(url)
    except ValueError:
        return False
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        return False
    if parsed.username is not None or parsed.password is not None or "@" in parsed.netloc:
        return False
    host = (parsed.hostname or "").lower().strip()
    return bool(host) and ("." in host or host in ("localhost", "::1"))


def is_contained(path: pathlib.Path, root: pathlib.Path) -> bool:
    if path.is_symlink():
        return False
    try:
        return path.resolve().is_relative_to(root)
    except OSError:
        return False


def validate_model_json(path: pathlib.Path, root: pathlib.Path) -> list[str]:
    if not is_contained(path, root) or not path.is_file():
        return [f"Missing or invalid model.json: {path}"]
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return [f"Invalid JSON in {path}: {exc}"]
    if not isinstance(payload, Mapping):
        return [f"Expected JSON object in {path}."]

    errors: list[str] = []
    if not is_non_empty_str(payload.get("name")):
        errors.append(f"Missing or empty 'name' in {path}.")
    url = payload.get("url")
    if not isinstance(url, str) or not url.strip():
        errors.append(f"Missing or empty 'url' in {path}.")
    elif not is_valid_http_url(url):
        errors.append(f"Invalid 'url' in {path}: {url!r}.")
    for field in ("org", "architecture", "params"):
        val = payload.get(field)
        if not is_non_empty_str(val):
            errors.append(f"Missing or empty {field!r} in {path}.")
        elif has_unsafe_display_chars(val):
            errors.append(f"Unsafe characters in {field!r} in {path}: {val!r}.")
    mtype = payload.get("model_type")
    if not is_non_empty_str(mtype):
        errors.append(f"Missing or empty 'model_type' in {path}.")
    elif mtype not in MODEL_TYPE_OPTIONS:
        errors.append(f"Invalid 'model_type' {mtype!r} in {path}; expected one of {MODEL_TYPE_OPTIONS}.")
    if not isinstance(payload.get("open_weights"), bool):
        errors.append(f"Missing or non-boolean 'open_weights' in {path}.")
    return errors


def validate_jsonl_file(
    path: pathlib.Path,
    *,
    allow_non_full: bool,
    strict_error_rates: bool,
) -> tuple[list[str], list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    seen_subtasks: list[str] = []

    if not allow_non_full and path.name.lower().endswith(NON_FULL_FILE_SUFFIXES):
        errors.append(f"Non-full Debug/Compact file is not allowed: {path.name}")

    expected_task, expected_lang = EXPECTED_SVQ_FILES.get(path.name, (None, None))
    lines = path.read_text(encoding="utf-8").splitlines()
    non_empty = 0

    for line_no, raw in enumerate(lines, start=1):
        line = raw.strip()
        if not line:
            continue
        non_empty += 1
        loc = f"{path.name}:{line_no}"
        try:
            rec = json.loads(line)
        except json.JSONDecodeError as exc:
            errors.append(f"Invalid JSON at {loc}: {exc}")
            continue
        if not isinstance(rec, Mapping):
            errors.append(f"Expected JSON object at {loc}.")
            continue

        for field in ("name", "sub_task_name"):
            if not is_non_empty_str(rec.get(field)):
                errors.append(f"Missing or empty {field!r} at {loc}.")
        if is_non_empty_str(rec.get("sub_task_name")):
            seen_subtasks.append(rec["sub_task_name"])

        meta = rec.get("task_metadata")
        main_score = ""
        if not isinstance(meta, Mapping):
            errors.append(f"Missing or invalid 'task_metadata' at {loc}.")
        else:
            for field in ("name", "type", "main_score"):
                if not is_non_empty_str(meta.get(field)):
                    errors.append(f"Missing or empty 'task_metadata.{field}' at {loc}.")
            tname = meta.get("name")
            if not allow_non_full and isinstance(tname, str) and tname.strip().lower().endswith(NON_FULL_TASK_SUFFIXES):
                errors.append(f"Non-full Debug/Compact task_metadata.name={tname!r} at {loc}.")
            if expected_task and tname != expected_task:
                errors.append(f"Expected task_metadata.name={expected_task!r} at {loc}, got {tname!r}.")
            if expected_lang and meta.get("eval_langs") != [expected_lang]:
                errors.append(f"Expected eval_langs={[expected_lang]!r} at {loc}, got {meta.get('eval_langs')!r}.")
            if is_non_empty_str(meta.get("main_score")):
                main_score = meta["main_score"]

        scores = rec.get("scores")
        if not isinstance(scores, list) or not scores:
            errors.append(f"Missing or empty 'scores' list at {loc}.")
            continue
        seen_metrics: set[str] = set()
        for idx, score in enumerate(scores):
            if not isinstance(score, Mapping):
                errors.append(f"Expected score object at {loc} scores[{idx}].")
                continue
            metric = score.get("metric")
            if not is_non_empty_str(metric):
                errors.append(f"Missing metric name at {loc} scores[{idx}].")
                continue
            seen_metrics.add(metric)
            val = score.get("value")
            if metric in ERROR_RATE_METRICS:
                if not is_finite_number(val) or not (0.0 <= float(val) <= 1.0):
                    errors.append(f"Invalid {metric}={val!r} at {loc}.")
                elif float(val) > 0.0:
                    msg = f"Non-zero {metric}={float(val):.6f} at {loc}."
                    (errors if strict_error_rates else warnings).append(msg)
            elif not is_finite_number(val):
                errors.append(f"Non-finite score value for {metric!r}={val!r} at {loc}.")
        if main_score and main_score not in seen_metrics:
            errors.append(f"Primary metric {main_score!r} missing from scores at {loc}.")

    if non_empty == 0:
        errors.append(f"Empty JSONL file: {path.name}")
    if expected_task:
        missing_sub = [s for s in EXPECTED_SUBTASKS if s not in seen_subtasks]
        if missing_sub:
            errors.append(f"{path.name}: missing required sub-tasks {missing_sub}.")
    return errors, warnings, seen_subtasks


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--results-dir", type=pathlib.Path, required=True, help="Root results directory.")
    parser.add_argument("--model", required=True, help="Model directory slug under --results-dir.")
    parser.add_argument("--allow-non-full", action="store_true", help="Allow Debug/Compact JSONL files.")
    parser.add_argument(
        "--no-strict-error-rates",
        action="store_true",
        help="Warn instead of failing on non-zero NoResultRate.",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    root = args.results_dir.expanduser().resolve()
    target = root / args.model
    if not is_contained(target, root) or not target.is_dir():
        print(f"ERROR: Model directory not found or invalid: {target}", file=sys.stderr)
        return 1

    errors: list[str] = []
    warnings: list[str] = []
    errors.extend(validate_model_json(target / "model.json", root))

    jsonl_files = sorted(p for p in target.iterdir() if p.is_file() and p.suffix == ".jsonl")
    if not jsonl_files:
        errors.append(f"No .jsonl files found under {target}.")

    for expected_name in EXPECTED_SVQ_FILES:
        if not (target / expected_name).is_file():
            errors.append(f"Missing expected SVQ submission file: {expected_name}")

    checked_summary: dict[str, int] = {}
    for jf in jsonl_files:
        if not is_contained(jf, root):
            errors.append(f"Symlink or out-of-root file not allowed: {jf}")
            continue
        f_err, f_warn, subtasks = validate_jsonl_file(
            jf,
            allow_non_full=args.allow_non_full,
            strict_error_rates=not args.no_strict_error_rates,
        )
        errors.extend(f_err)
        warnings.extend(f_warn)
        checked_summary[jf.name] = len(subtasks)

    result = {
        "status": "pass" if not errors else "fail",
        "model": args.model,
        "files_checked": checked_summary,
        "warnings": warnings,
        "errors": errors,
    }
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
