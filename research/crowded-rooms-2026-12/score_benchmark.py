#!/usr/bin/env python3
"""Paired cluster-bootstrap scorer for the Sealed Crowded-Rooms Open Benchmark.

Enforces:
  1. Frozen scorecard text normalization (`norm`: NFC, lowercase, ё→е, alphanumeric
     words) and `jiwer==4.0.0` exact alignment.
  2. Strict input validation: every clip ID present, zero duplicates/missing rows,
     exact `audio_sha256` match against `manifest.json`, zero `FAILED`/`UNREADABLE`
     outputs, exit_code == 0.
  3. Cluster-bootstrap 95% intervals (2,000 fixed-seed draws, grouped by speaker
     where available, else recording, else sentence, else clip; Bisani & Ney 2004).
  4. Strict pre-declared rival roster: a candidate ranks "first" on a row ONLY if
     every declared rival has a valid complete run on that row AND the candidate
     beats every rival strictly outside the paired 95% CI. Missing or incomplete
     rivals block "first".
  5. Separate model-only (`lock=off`) and Voice Profile (`lock=on`) tracks; SVQ
     rows are excluded from `lock=on` ranking because SVQ speakers appeared in a
     Voice Lock pilot.

Usage:
    uv run --quiet --with jiwer==4.0.0 --with numpy python3 score_benchmark.py \\
      --manifest /mnt/data/crowded-rooms/sealed/manifest.json \\
      --candidate openramble-v4=/path/to/v4.jsonl \\
      --rivals whisper-v3=/path/to/whisper.jsonl ... \\
      --out /path/to/report
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import importlib.metadata
import json
import math
import re
import sys
import unicodedata
import zlib
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from spec import (  # noqa: E402
    BAD_TAKE_WER,
    BOOTSTRAP_DRAWS,
    BOOTSTRAP_SEED,
    DECLARED_RIVALS,
    SCHEMA_VERSION,
    SUITE_BY_NAME,
    SUITES,
)

WORD_RE = re.compile(r"[^\W_]+")
ANNOTATION_RE = re.compile(r"\[[^\]]+\]")


def norm(text: str) -> str:
    """Exact OpenRamble scorecard normalization: NFC, lowercase, ё→е, alphanumeric runs."""
    return " ".join(WORD_RE.findall(unicodedata.normalize("NFC", text or "").lower().replace("ё", "е")))


def words_of(text: str) -> list[str]:
    return norm(text).split()


def invented_word_count(text: str) -> int:
    """Words invented from non-speech, excluding bracketed annotations like [BLANK_AUDIO]."""
    return len(norm(ANNOTATION_RE.sub(" ", text or "")).split())


def intruded_words(hypothesis: str, reference: str, background: list[dict]) -> int:
    """Count background words (>= 4 chars) appearing in hypothesis above reference count."""
    out = collections.Counter(words_of(hypothesis))
    ref = collections.Counter(words_of(reference))
    said = collections.Counter(w for b in (background or []) for w in words_of(b.get("text", "")))
    return sum(min(out[w] - ref[w], said[w]) for w in out if len(w) >= 4 and out[w] > ref[w] and said[w])


def wer_counts_one(reference: str, hypothesis: str) -> tuple[int, int, int, int, int]:
    """Return (errors, ref_words, subs, dels, ins) via pinned jiwer==4.0.0."""
    import jiwer

    r = norm(reference)
    h = norm(hypothesis)
    if not r:
        ins = len(h.split())
        return ins, 0, 0, 0, ins
    if not h:
        n = len(r.split())
        return n, n, 0, n, 0
    out = jiwer.process_words([r], [h])
    ref_w = out.hits + out.substitutions + out.deletions
    errs = out.substitutions + out.deletions + out.insertions
    return int(errs), int(ref_w), int(out.substitutions), int(out.deletions), int(out.insertions)


def check_jiwer_pin(*, strict: bool = True) -> str:
    ver = importlib.metadata.version("jiwer")
    if strict and ver != "4.0.0":
        raise RuntimeError(f"Frozen scorer requires jiwer==4.0.0, found {ver}")
    return ver


def group_key(clip: dict) -> str:
    """Cluster-bootstrap resampling unit: speaker > recording > sentence > clip."""
    if clip.get("speaker") not in (None, ""):
        return f"p:{clip['speaker']}"
    if clip.get("recording") not in (None, ""):
        return f"m:{clip['recording']}"
    sent = norm(clip.get("sentence") or clip.get("reference") or "")
    if sent:
        return f"s:{zlib.crc32(sent.encode()):08x}"
    return f"c:{clip['id']}"


def _group_sums(values: list[float], groups: list[str]) -> np.ndarray:
    arr = np.asarray(values, dtype=np.float64)
    place: dict[str, int] = {}
    idx = np.fromiter((place.setdefault(g, len(place)) for g in groups), dtype=np.int64, count=len(values))
    return np.bincount(idx, weights=arr, minlength=len(place))


def _bootstrap_indices(n_groups: int, draws: int = BOOTSTRAP_DRAWS, seed: int = BOOTSTRAP_SEED) -> np.ndarray:
    rng = np.random.default_rng(seed + n_groups * 1009)
    return rng.integers(0, n_groups, size=(draws, n_groups), dtype=np.int32)


def bootstrap_ratio(
    top: list[float],
    bottom: list[float],
    groups: list[str],
    *,
    scale: float = 1.0,
    draws: int = BOOTSTRAP_DRAWS,
) -> tuple[float, list[float], int]:
    """Point estimate sum(top)/sum(bottom)*scale and 95% cluster-bootstrap CI."""
    if not top:
        return 0.0, [0.0, 0.0], 0
    g_top = _group_sums(top, groups)
    g_bot = _group_sums(bottom, groups)
    n_g = len(g_top)
    denom = float(g_bot.sum())
    point = (float(g_top.sum()) / denom * scale) if denom > 0 else 0.0
    idx = _bootstrap_indices(n_g, draws=draws)
    b_top = g_top[idx].sum(axis=1)
    b_bot = g_bot[idx].sum(axis=1)
    ratios = np.divide(b_top, b_bot, out=np.zeros(draws, dtype=np.float64), where=b_bot > 0) * scale
    ratios.sort()
    lo = float(ratios[int(0.025 * (draws - 1))])
    hi = float(ratios[int(0.975 * (draws - 1))])
    return point, [lo, hi], n_g


def bootstrap_paired_diff(
    top_a: list[float],
    bot_a: list[float],
    top_b: list[float],
    bot_b: list[float],
    groups: list[str],
    *,
    scale: float = 1.0,
    lower_is_better: bool = True,
    draws: int = BOOTSTRAP_DRAWS,
) -> dict:
    """Paired cluster-bootstrap difference (A - B) on identical group draws."""
    if not top_a:
        return {"diff": 0.0, "ci95": [0.0, 0.0], "shown": False, "status": "level"}
    ga_t, ga_b = _group_sums(top_a, groups), _group_sums(bot_a, groups)
    gb_t, gb_b = _group_sums(top_b, groups), _group_sums(bot_b, groups)
    idx = _bootstrap_indices(len(ga_t), draws=draws)

    def _r(t: np.ndarray, b: np.ndarray) -> np.ndarray:
        bt, bb = t[idx].sum(axis=1), b[idx].sum(axis=1)
        return np.divide(bt, bb, out=np.zeros(draws, dtype=np.float64), where=bb > 0) * scale

    pa = (float(ga_t.sum()) / float(ga_b.sum()) * scale) if float(ga_b.sum()) > 0 else 0.0
    pb = (float(gb_t.sum()) / float(gb_b.sum()) * scale) if float(gb_b.sum()) > 0 else 0.0
    diff_pt = pa - pb
    diffs = _r(ga_t, ga_b) - _r(gb_t, gb_b)
    diffs.sort()
    lo = float(diffs[int(0.025 * (draws - 1))])
    hi = float(diffs[int(0.975 * (draws - 1))])
    shown = not (lo <= 0.0 <= hi)
    if not shown:
        status = "level"
    elif lower_is_better:
        status = "better" if hi < 0.0 else "worse"
    else:
        status = "better" if lo > 0.0 else "worse"
    return {
        "diff": round(diff_pt, 4),
        "ci95": [round(lo, 4), round(hi, 4)],
        "shown": shown,
        "status": status,
    }


def load_predictions(path: Path) -> dict[str, dict]:
    """Load JSONL predictions keyed by clip ID; reject duplicate IDs immediately."""
    rows: dict[str, dict] = {}
    for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        obj = json.loads(line)
        cid = obj.get("id")
        if not cid or not isinstance(cid, str):
            raise ValueError(f"{path}:{lineno}: missing string 'id'")
        if cid in rows:
            raise ValueError(f"{path}:{lineno}: duplicate clip id {cid!r}")
        rows[cid] = obj
    return rows


def validate_predictions(clips: list[dict], preds: dict[str, dict], *, allow_missing_hash: bool = False) -> list[dict]:
    """Validate that predictions match exact clip IDs, audio digests, and clean status."""
    expected_ids = {c["id"] for c in clips}
    found_ids = set(preds.keys()) & expected_ids
    missing = expected_ids - found_ids
    if missing:
        raise ValueError(f"Incomplete predictions: missing {len(missing)} clips (e.g. {sorted(missing)[:3]})")

    ordered: list[dict] = []
    for clip in clips:
        row = preds[clip["id"]]
        text = row.get("text")
        if (
            not isinstance(text, str)
            or text.strip() in ("FAILED", "UNREADABLE")
            or row.get("error")
            or row.get("failed")
            or row.get("missing")
            or row.get("status", "ok") not in ("ok", "success")
        ):
            raise ValueError(f"Invalid prediction row for {clip['id']}: status/text failure")
        for code_field in ("exit_code", "returncode"):
            if code_field in row and (type(row[code_field]) is not int or row[code_field] != 0):
                raise ValueError(f"Non-zero {code_field} for {clip['id']}")
        if "decoded_seconds" in row:
            sec = row["decoded_seconds"]
            if type(sec) not in (int, float) or sec <= 0 or not math.isfinite(sec):
                raise ValueError(f"Invalid decoded_seconds for {clip['id']}: {sec!r}")
        if not allow_missing_hash or "audio_sha256" in row:
            if row.get("audio_sha256") != clip["audio_sha256"]:
                raise ValueError(
                    f"audio_sha256 mismatch for {clip['id']}: "
                    f"expected {clip['audio_sha256'][:12]}, got {str(row.get('audio_sha256'))[:12]}"
                )
        ordered.append(row)
    return ordered


def _pause_leak_words_one(clip: dict, pred: dict) -> tuple[int, str]:
    """Count bystander words leaked during a CR-Ramble-Pause pause window.

    Uses exact timestamped words inside [pause_start_s, pause_end_s] when the
    prediction supplies `words: [{word/text, start_s, end_s}]`; otherwise falls
    back to bystander-matched words (len >= 4) plus excess insertions above owner ref.
    """
    p0 = float(clip["pause_start_s"])
    p1 = float(clip["pause_end_s"])
    ts_words = pred.get("words")
    if isinstance(ts_words, list) and all(isinstance(w, dict) and "start_s" in w for w in ts_words):
        leaked = 0
        for w in ts_words:
            s0 = float(w["start_s"])
            s1 = float(w.get("end_s", s0))
            mid = 0.5 * (s0 + s1)
            tok = w.get("word") if "word" in w else w.get("text", "")
            if p0 <= mid <= p1 and norm(str(tok)):
                leaked += len(norm(str(tok)).split())
        return leaked, "timestamped"

    # Text-only mode: count bystander words matched in excess of owner reference.
    byst = intruded_words(pred["text"], clip["reference"], clip.get("background", []))
    return byst, "bystander_match"


def score_suite(
    suite_name: str,
    clips: list[dict],
    ordered_preds: list[dict],
    *,
    draws: int = BOOTSTRAP_DRAWS,
) -> dict:
    """Compute primary & secondary metrics plus raw per-clip numerators/denominators for pairing."""
    spec = SUITE_BY_NAME[suite_name]
    groups = [group_key(c) for c in clips]
    texts = [p["text"] for p in ordered_preds]

    if spec.metric == "wer":
        errs_l, refw_l, bad_l, intr_l, ones = [], [], [], [], []
        for c, t in zip(clips, texts):
            e, rw, _, _, _ = wer_counts_one(c["reference"], t)
            errs_l.append(float(e))
            refw_l.append(float(rw))
            bad_l.append(1.0 if (rw > 0 and e / rw > BAD_TAKE_WER) else 0.0)
            intr_l.append(float(intruded_words(t, c["reference"], c.get("background", []))))
            ones.append(1.0)
        wer, wer_ci, n_g = bootstrap_ratio(errs_l, refw_l, groups, scale=100.0, draws=draws)
        bad, bad_ci, _ = bootstrap_ratio(bad_l, ones, groups, scale=100.0, draws=draws)
        intr, intr_ci, _ = bootstrap_ratio(intr_l, refw_l, groups, scale=100.0, draws=draws)
        return {
            "suite": suite_name,
            "metric": "wer_pct",
            "unit": "WER %",
            "lower_is_better": True,
            "value": round(wer, 3),
            "ci95": [round(x, 3) for x in wer_ci],
            "clips": len(clips),
            "groups": n_g,
            "errors": int(sum(errs_l)),
            "denominator": int(sum(refw_l)),
            "secondary": {
                "bad_take_pct": round(bad, 2),
                "bad_take_ci95": [round(x, 2) for x in bad_ci],
                "intrusion_per_100w": round(intr, 3),
                "intrusion_ci95": [round(x, 3) for x in intr_ci],
            },
            "_primary": (errs_l, refw_l, 100.0, groups),
        }

    if spec.metric == "wpm":
        w_l = [float(invented_word_count(t)) for t in texts]
        s_l = [float(c["seconds"]) for c in clips]
        ne_l = [1.0 if w > 0 else 0.0 for w in w_l]
        ones = [1.0] * len(clips)
        wpm, wpm_ci, n_g = bootstrap_ratio(w_l, s_l, groups, scale=60.0, draws=draws)
        ne, ne_ci, _ = bootstrap_ratio(ne_l, ones, groups, scale=100.0, draws=draws)
        return {
            "suite": suite_name,
            "metric": "wpm",
            "unit": "words/min",
            "lower_is_better": True,
            "value": round(wpm, 3),
            "ci95": [round(x, 3) for x in wpm_ci],
            "clips": len(clips),
            "groups": n_g,
            "words": int(sum(w_l)),
            "seconds": round(sum(s_l), 2),
            "secondary": {
                "nonempty_pct": round(ne, 2),
                "nonempty_ci95": [round(x, 2) for x in ne_ci],
            },
            "_primary": (w_l, s_l, 60.0, groups),
        }

    if spec.metric == "ramble_pause":
        errs_l, refw_l, leak_l, psec_l, intr_l = [], [], [], [], []
        leak_modes: set[str] = set()
        for c, p in zip(clips, ordered_preds):
            e, rw, _, _, _ = wer_counts_one(c["reference"], p["text"])
            errs_l.append(float(e))
            refw_l.append(float(rw))
            lw, mode = _pause_leak_words_one(c, p)
            leak_modes.add(mode)
            leak_l.append(float(lw))
            psec_l.append(float(c["pause_seconds"]))
            intr_l.append(float(intruded_words(p["text"], c["reference"], c.get("background", []))))
        wer, wer_ci, n_g = bootstrap_ratio(errs_l, refw_l, groups, scale=100.0, draws=draws)
        leak_wpm, leak_ci, _ = bootstrap_ratio(leak_l, psec_l, groups, scale=60.0, draws=draws)
        intr, intr_ci, _ = bootstrap_ratio(intr_l, refw_l, groups, scale=100.0, draws=draws)
        return {
            "suite": suite_name,
            "metric": "owner_wer_pct",
            "unit": "WER %",
            "lower_is_better": True,
            "value": round(wer, 3),
            "ci95": [round(x, 3) for x in wer_ci],
            "clips": len(clips),
            "groups": n_g,
            "errors": int(sum(errs_l)),
            "denominator": int(sum(refw_l)),
            "secondary": {
                "pause_leak_wpm": round(leak_wpm, 3),
                "pause_leak_ci95": [round(x, 3) for x in leak_ci],
                "pause_leak_words": int(sum(leak_l)),
                "pause_seconds": round(sum(psec_l), 2),
                "pause_leak_mode": sorted(leak_modes),
                "bystander_intrusion_per_100w": round(intr, 3),
                "bystander_intrusion_ci95": [round(x, 3) for x in intr_ci],
            },
            "_primary": (errs_l, refw_l, 100.0, groups),
            "_pause_leak": (leak_l, psec_l, 60.0, groups),
        }

    if spec.metric == "words":
        w_l = [float(invented_word_count(t)) for t in texts]
        ones = [1.0] * len(clips)
        ne_l = [1.0 if w > 0 else 0.0 for w in w_l]
        w_per_100, ci, n_g = bootstrap_ratio(w_l, ones, groups, scale=100.0, draws=draws)
        total_w = int(sum(w_l))
        return {
            "suite": suite_name,
            "metric": "words_per_100_clips",
            "unit": "words/100c",
            "lower_is_better": True,
            "value": round(w_per_100, 3),
            "ci95": [round(x, 3) for x in ci],
            "clips": len(clips),
            "groups": n_g,
            "total_words": total_w,
            "nonempty_clips": int(sum(ne_l)),
            "_primary": (w_l, ones, 100.0, groups),
        }

    if spec.metric == "short_reply":
        # Separate clean_reply, noisy_reply, and silence sub-suites.
        sub_stats: dict[str, dict] = {}
        reply_kept_l, reply_ones, reply_groups = [], [], []
        for sub in ("clean_reply", "noisy_reply", "silence"):
            idxs = [i for i, c in enumerate(clips) if c.get("subsuite") == sub]
            if not idxs:
                continue
            sub_g = [groups[i] for i in idxs]
            ones = [1.0] * len(idxs)
            if sub == "silence":
                fa_l = [1.0 if invented_word_count(texts[i]) > 0 else 0.0 for i in idxs]
                fa_pct, fa_ci, ng = bootstrap_ratio(fa_l, ones, sub_g, scale=100.0, draws=draws)
                sub_stats[sub] = {
                    "clips": len(idxs),
                    "groups": ng,
                    "false_accepts": int(sum(fa_l)),
                    "false_accept_pct": round(fa_pct, 3),
                    "ci95": [round(x, 3) for x in fa_ci],
                }
            else:
                kept_l = [1.0 if len(words_of(texts[i])) > 0 else 0.0 for i in idxs]
                kp, k_ci, ng = bootstrap_ratio(kept_l, ones, sub_g, scale=100.0, draws=draws)
                sub_stats[sub] = {
                    "clips": len(idxs),
                    "groups": ng,
                    "kept": int(sum(kept_l)),
                    "kept_pct": round(kp, 3),
                    "ci95": [round(x, 3) for x in k_ci],
                }
                reply_kept_l.extend(kept_l)
                reply_ones.extend(ones)
                reply_groups.extend(sub_g)
        overall_kept, overall_ci, n_g = bootstrap_ratio(reply_kept_l, reply_ones, reply_groups, scale=100.0, draws=draws)
        return {
            "suite": suite_name,
            "metric": "reply_kept_pct",
            "unit": "kept %",
            "lower_is_better": False,
            "value": round(overall_kept, 3),
            "ci95": [round(x, 3) for x in overall_ci],
            "clips": len(clips),
            "groups": n_g,
            "secondary": sub_stats,
            "_primary": (reply_kept_l, reply_ones, 100.0, reply_groups),
        }

    raise ValueError(f"Unsupported metric kind {spec.metric!r}")


def strip_private(entry: dict) -> dict:
    return {k: v for k, v in entry.items() if not k.startswith("_")}


def evaluate_board(
    manifest: dict,
    candidate_name: str,
    candidate_preds: dict[str, dict],
    rival_preds: dict[str, dict[str, dict]],
    *,
    declared_rivals: tuple[str, ...] = DECLARED_RIVALS,
    lock_mode: str = "off",
    suites: list[str] | None = None,
    draws: int = BOOTSTRAP_DRAWS,
    allow_missing_hash: bool = False,
) -> dict:
    """Score candidate vs full declared rival roster with strict paired-CI 'first' rules."""
    rows_out: list[dict] = []
    manifest_suites: dict[str, list[dict]] = manifest["suites"]
    selected = suites or [s.name for s in SUITES if s.name in manifest_suites]

    for sname in selected:
        if sname not in manifest_suites:
            continue
        spec = SUITE_BY_NAME[sname]
        clips = manifest_suites[sname]
        if not clips:
            continue

        cand_ordered = validate_predictions(clips, candidate_preds, allow_missing_hash=allow_missing_hash)
        cand_scored = score_suite(sname, clips, cand_ordered, draws=draws)

        comparisons: dict[str, dict] = {}
        missing_rivals: list[str] = []
        rivals_scored_all_better = True

        # Check every pre-declared rival (skip self if candidate is itself in DECLARED_RIVALS).
        active_roster = [r for r in declared_rivals if r != candidate_name]
        for rname in active_roster:
            if rname not in rival_preds:
                missing_rivals.append(rname)
                comparisons[rname] = {"status": "missing"}
                continue
            try:
                r_ordered = validate_predictions(clips, rival_preds[rname], allow_missing_hash=allow_missing_hash)
            except ValueError as exc:
                missing_rivals.append(rname)
                comparisons[rname] = {"status": "invalid", "reason": str(exc)}
                continue
            r_scored = score_suite(sname, clips, r_ordered, draws=draws)
            ct, cb, sc, gr = cand_scored["_primary"]
            rt, rb, _, _ = r_scored["_primary"]
            paired = bootstrap_paired_diff(
                ct, cb, rt, rb, gr,
                scale=sc,
                lower_is_better=cand_scored["lower_is_better"],
                draws=draws,
            )
            comp_entry = {
                "value": r_scored["value"],
                "ci95": r_scored["ci95"],
                "paired": paired,
            }
            if "_pause_leak" in cand_scored and "_pause_leak" in r_scored:
                plt, plb, plsc, plg = cand_scored["_pause_leak"]
                rlt, rlb, _, _ = r_scored["_pause_leak"]
                comp_entry["pause_leak_paired"] = bootstrap_paired_diff(
                    plt, plb, rlt, rlb, plg, scale=plsc, lower_is_better=True, draws=draws
                )
            comparisons[rname] = comp_entry
            if paired["status"] != "better":
                rivals_scored_all_better = False

        # Determine ranking status under strict no-cherry-picking rules.
        if lock_mode == "on" and spec.lock_ranking_excluded:
            rank_status = "excluded_voice_lock_pilot"
        elif missing_rivals:
            rank_status = f"blocked (missing {len(missing_rivals)}/{len(active_roster)} declared rivals)"
        elif not active_roster:
            rank_status = "no_rivals_declared"
        elif rivals_scored_all_better:
            rank_status = "first"
        else:
            worse = [r for r, c in comparisons.items() if c.get("paired", {}).get("status") == "worse"]
            rank_status = "behind" if worse else "level"

        rows_out.append({
            "suite": sname,
            "category": spec.category,
            "language": spec.language,
            "target_note": spec.target_note,
            "candidate": strip_private(cand_scored),
            "rank_status": rank_status,
            "missing_rivals": missing_rivals,
            "rivals": comparisons,
        })

    return {
        "schema": SCHEMA_VERSION,
        "split": manifest.get("split"),
        "lock_mode": lock_mode,
        "candidate": candidate_name,
        "declared_rivals": list(declared_rivals),
        "bootstrap_draws": draws,
        "bootstrap_seed": BOOTSTRAP_SEED,
        "rows": rows_out,
    }


def render_markdown(board: dict) -> str:
    """Render a clean, honest Markdown leaderboard with 95% CIs and rank verdicts."""
    lines = [
        f"# Crowded-Rooms Benchmark — {board['candidate']} (`{board['split']}`, Voice Lock `{board['lock_mode']}`)",
        "",
        f"Paired 95% cluster-bootstrap intervals ({board['bootstrap_draws']} draws, seed `{board['bootstrap_seed']}`). "
        f"A row ranks **first** only when every pre-declared rival is scored on the exact same clips and beaten outside the 95% CI.",
        "",
        "| Suite | Category | Clips (Groups) | Candidate (95% CI) | Best Rival | Verdict | Notes |",
        "|---|---|---:|---:|---|---|---|",
    ]
    for row in board["rows"]:
        c = row["candidate"]
        val = f"{c['value']:.2f} [{c['ci95'][0]:.2f}, {c['ci95'][1]:.2f}] {c['unit']}"
        valid_rivals = [
            (rname, comp) for rname, comp in row["rivals"].items() if "value" in comp
        ]
        if valid_rivals:
            if c["lower_is_better"]:
                best_name, best_c = min(valid_rivals, key=lambda kv: kv[1]["value"])
            else:
                best_name, best_c = max(valid_rivals, key=lambda kv: kv[1]["value"])
            best_str = f"{best_name}: {best_c['value']:.2f} (Δ {best_c['paired']['diff']:+.2f})"
        else:
            best_str = "—"
        note = ""
        if "pause_leak_wpm" in c.get("secondary", {}):
            s = c["secondary"]
            note = f"pause leak: {s['pause_leak_wpm']:.2f} wpm, intr: {s['bystander_intrusion_per_100w']:.2f}/100w"
        elif "silence" in c.get("secondary", {}):
            s = c["secondary"]
            note = (
                f"clean {s.get('clean_reply', {}).get('kept_pct', 0):.1f}%, "
                f"noisy {s.get('noisy_reply', {}).get('kept_pct', 0):.1f}%, "
                f"sil FA {s.get('silence', {}).get('false_accepts', 0)}"
            )
        elif row.get("target_note"):
            note = row["target_note"]
        lines.append(
            f"| `{row['suite']}` | {row['category']} | {c['clips']} ({c['groups']}) | {val} | {best_str} | **{row['rank_status']}** | {note} |"
        )
    lines.append("")
    return "\n".join(lines)


def parse_named_path(spec_str: str) -> tuple[str, Path]:
    name, sep, path_str = spec_str.partition("=")
    if not sep or not name or not path_str:
        raise argparse.ArgumentTypeError(f"expected NAME=PATH, got {spec_str!r}")
    return name, Path(path_str)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True, help="Sealed or dev manifest.json")
    parser.add_argument("--candidate", type=parse_named_path, required=True, help="NAME=PREDICTIONS.jsonl")
    parser.add_argument("--rivals", type=parse_named_path, nargs="*", default=[],
                        help="Rival predictions as NAME=PREDICTIONS.jsonl")
    parser.add_argument("--declared-rivals", nargs="+", default=list(DECLARED_RIVALS),
                        help="Explicit declared rival roster required before ranking 'first'")
    parser.add_argument("--lock", choices=("off", "on"), default="off")
    parser.add_argument("--suites", nargs="+", help="Optional subset of suites to score")
    parser.add_argument("--draws", type=int, default=BOOTSTRAP_DRAWS)
    parser.add_argument("--out", type=Path, required=True, help="Output directory for board.json and board.md")
    args = parser.parse_args(argv)

    check_jiwer_pin(strict=True)
    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    cand_name, cand_path = args.candidate
    cand_preds = load_predictions(cand_path)
    rival_map = {name: load_predictions(p) for name, p in args.rivals}

    board = evaluate_board(
        manifest,
        cand_name,
        cand_preds,
        rival_map,
        declared_rivals=tuple(args.declared_rivals),
        lock_mode=args.lock,
        suites=args.suites,
        draws=args.draws,
    )
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "board.json").write_text(json.dumps(board, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    md = render_markdown(board)
    (args.out / "board.md").write_text(md, encoding="utf-8")
    print(md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
