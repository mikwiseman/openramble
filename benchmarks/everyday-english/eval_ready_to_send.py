#!/usr/bin/env python3
"""Blind quiet-English 'ready-to-send without edits' evaluator (Track G-everyday).

Measures how often dictation output can be sent without manual editing, broken
down by error category (punctuation, casing, numbers, names, negations,
asr_word_edits), with speaker-cluster bootstrap 95% confidence intervals and
blind A/B comparison (e.g. OpenRamble 0.70.2 vs 0.70.3).

Pure Python 3 standard library. Zero network access. Enforces public CC0 / CC-BY
license provenance on every clip in the manifest.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import random
import re
import sys
from collections import Counter, defaultdict
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any

ERROR_CATEGORIES = (
    "punctuation",
    "casing",
    "numbers",
    "names",
    "negations",
    "asr_word_edits",
)

ALLOWED_LICENSES = frozenset(
    {
        "CC0",
        "CC0-1.0",
        "CC-BY-2.0",
        "CC-BY-2.0-BE",
        "CC-BY-2.0-UK",
        "CC-BY-3.0",
        "CC-BY-4.0",
        "PUBLIC-DOMAIN",
    }
)

ALLOWED_STYLES = frozenset({"read", "spontaneous"})

NEGATION_WORDS = frozenset(
    {
        "no",
        "not",
        "never",
        "none",
        "nothing",
        "nobody",
        "nowhere",
        "neither",
        "nor",
        "without",
        "cannot",
        "can't",
        "cant",
        "don't",
        "dont",
        "doesn't",
        "doesnt",
        "didn't",
        "didnt",
        "won't",
        "wont",
        "wouldn't",
        "wouldnt",
        "shouldn't",
        "shouldnt",
        "couldn't",
        "couldnt",
        "isn't",
        "isnt",
        "aren't",
        "arent",
        "wasn't",
        "wasnt",
        "weren't",
        "werent",
        "haven't",
        "havent",
        "hasn't",
        "hasnt",
        "hadn't",
        "hadnt",
        "mustn't",
        "mustnt",
        "ain't",
        "hardly",
        "barely",
        "scarcely",
    }
)

NUMBER_WORDS = frozenset(
    {
        "zero",
        "one",
        "two",
        "three",
        "four",
        "five",
        "six",
        "seven",
        "eight",
        "nine",
        "ten",
        "eleven",
        "twelve",
        "thirteen",
        "fourteen",
        "fifteen",
        "sixteen",
        "seventeen",
        "eighteen",
        "nineteen",
        "twenty",
        "thirty",
        "forty",
        "fifty",
        "sixty",
        "seventy",
        "eighty",
        "ninety",
        "hundred",
        "thousand",
        "million",
        "billion",
        "first",
        "second",
        "third",
        "fourth",
        "fifth",
        "half",
        "quarter",
        "percent",
        "dollar",
        "dollars",
        "euro",
        "euros",
        "pound",
        "pounds",
        "cent",
        "cents",
    }
)

CURRENCY_SYMBOLS = frozenset({"$", "€", "£", "¥", "%"})

# Common sentence-initial or non-name capitalized English tokens.
NON_NAME_CAPS = frozenset({"I", "I'm", "I've", "I'd", "I'll", "OK", "Okay"})

_PUNCT_EDGE_RE = re.compile(r"^[^\w$€£¥%]+|[^\w$€£¥%]+$")
_SMART_QUOTES = str.maketrans(
    {
        "\u2018": "'",
        "\u2019": "'",
        "\u201c": '"',
        "\u201d": '"',
        "\u2013": "-",
        "\u2014": "-",
        "\u2026": "...",
    }
)


@dataclass(frozen=True)
class ClipSpec:
    clip_id: str
    speaker_id: str
    style: str  # "read" | "spontaneous"
    license: str
    reference: str
    names: tuple[str, ...] = ()
    audio_path: str = ""
    audio_sha256: str = ""
    source: str = ""


@dataclass(frozen=True)
class ClipScore:
    clip_id: str
    speaker_id: str
    style: str
    ready_to_send: bool
    blank_output: bool
    ref_word_count: int
    word_edits: int
    char_edits: int
    missed_question: bool
    false_question: bool
    categories: tuple[str, ...]
    primary_category: str | None


def normalize_whitespace(text: str) -> str:
    return " ".join(text.translate(_SMART_QUOTES).strip().split())


def strip_token_punct(tok: str) -> str:
    return _PUNCT_EDGE_RE.sub("", tok)


def word_tokens(text: str, *, lower: bool = True) -> list[str]:
    norm = normalize_whitespace(text)
    if lower:
        norm = norm.lower()
    out: list[str] = []
    for raw in norm.split():
        cleaned = re.sub(r"[^\w'$€£¥%\.-]", "", raw)
        cleaned = cleaned.strip(".,!?;:\"'()-")
        if cleaned:
            out.append(cleaned)
    return out


def alpha_num_tokens(text: str, *, lower: bool = True) -> list[str]:
    norm = normalize_whitespace(text)
    if lower:
        norm = norm.lower()
    out: list[str] = []
    for raw in norm.split():
        cleaned = re.sub(r"[^0-9a-zA-Zа-яА-ЯёЁ']", "", raw).strip("'")
        if cleaned:
            out.append(cleaned)
    return out


def levenshtein(seq_a: list[Any] | str, seq_b: list[Any] | str) -> int:
    if seq_a == seq_b:
        return 0
    n, m = len(seq_a), len(seq_b)
    if n == 0:
        return m
    if m == 0:
        return n
    prev = list(range(m + 1))
    for i, a in enumerate(seq_a, start=1):
        curr = [i] + [0] * m
        for j, b in enumerate(seq_b, start=1):
            cost = 0 if a == b else 1
            curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
        prev = curr
    return prev[m]


def align_tokens(ref: list[str], hyp: list[str]) -> list[tuple[str | None, str | None]]:
    """Deterministic Levenshtein alignment returning (ref_tok, hyp_tok) pairs."""
    n, m = len(ref), len(hyp)
    dp = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1):
        dp[i][0] = i
    for j in range(m + 1):
        dp[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            cost = 0 if ref[i - 1] == hyp[j - 1] else 1
            dp[i][j] = min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
    pairs: list[tuple[str | None, str | None]] = []
    i, j = n, m
    while i > 0 or j > 0:
        if i > 0 and j > 0 and dp[i][j] == dp[i - 1][j - 1] + (0 if ref[i - 1] == hyp[j - 1] else 1):
            pairs.append((ref[i - 1], hyp[j - 1]))
            i -= 1
            j -= 1
        elif i > 0 and dp[i][j] == dp[i - 1][j] + 1:
            pairs.append((ref[i - 1], None))
            i -= 1
        else:
            pairs.append((None, hyp[j - 1]))
            j -= 1
    pairs.reverse()
    return pairs


def is_number_token(tok: str) -> bool:
    low = tok.lower()
    if any(ch.isdigit() for ch in tok):
        return True
    if any(sym in tok for sym in CURRENCY_SYMBOLS):
        return True
    return low in NUMBER_WORDS


def is_negation_token(tok: str) -> bool:
    return tok.lower().strip(".,!?;:\"'()") in NEGATION_WORDS


def extract_reference_names(reference: str, explicit_names: tuple[str, ...]) -> set[str]:
    """Names declared in the manifest plus mid-sentence capitalized proper nouns."""
    names = {strip_token_punct(n).lower() for n in explicit_names if strip_token_punct(n)}
    raw_tokens = normalize_whitespace(reference).split()
    sentence_start = True
    for raw in raw_tokens:
        core = strip_token_punct(raw)
        if not sentence_start and core and core[0].isupper() and core not in NON_NAME_CAPS:
            if not any(ch.isdigit() for ch in core):
                names.add(core.lower())
        sentence_start = raw.endswith((".", "!", "?", "…"))
    return names


def extract_punctuation_skeleton(text: str) -> list[str]:
    """Sequence of punctuation marks attached to tokens (commas, periods, ?, !, :, ;, quotes)."""
    norm = normalize_whitespace(text)
    return re.findall(r"[.,!?;:\-\"()]+", norm)


def terminal_mark(text: str) -> str:
    norm = normalize_whitespace(text)
    if norm and norm[-1] in ".!?":
        return norm[-1]
    return ""


def score_clip(spec: ClipSpec, hypothesis: str) -> ClipScore:
    ref_norm = normalize_whitespace(spec.reference)
    hyp_norm = normalize_whitespace(hypothesis)
    ready_to_send = ref_norm == hyp_norm and bool(ref_norm)
    blank_output = len(hyp_norm) == 0

    ref_words_ci = alpha_num_tokens(ref_norm, lower=True)
    hyp_words_ci = alpha_num_tokens(hyp_norm, lower=True)
    word_edits = levenshtein(ref_words_ci, hyp_words_ci)
    char_edits = levenshtein(ref_norm, hyp_norm)

    ref_end = terminal_mark(ref_norm)
    hyp_end = terminal_mark(hyp_norm)
    missed_q = ref_end == "?" and hyp_end != "?"
    false_q = ref_end != "?" and hyp_end == "?"

    if ready_to_send:
        return ClipScore(
            clip_id=spec.clip_id,
            speaker_id=spec.speaker_id,
            style=spec.style,
            ready_to_send=True,
            blank_output=False,
            ref_word_count=len(ref_words_ci),
            word_edits=0,
            char_edits=0,
            missed_question=False,
            false_question=False,
            categories=(),
            primary_category=None,
        )

    categories: set[str] = set()
    ref_names = extract_reference_names(ref_norm, spec.names)

    # 1. Punctuation check (compare punctuation skeleton & terminal mark).
    if extract_punctuation_skeleton(ref_norm) != extract_punctuation_skeleton(hyp_norm):
        categories.add("punctuation")

    # 2. Word-level alignment (case-insensitive, keeping currency/number tokens).
    ref_rich = word_tokens(ref_norm, lower=True)
    hyp_rich = word_tokens(hyp_norm, lower=True)
    aligned = align_tokens(ref_rich, hyp_rich)

    # Also align case-sensitive tokens to catch casing & name-casing issues.
    ref_cs = word_tokens(ref_norm, lower=False)
    hyp_cs = word_tokens(hyp_norm, lower=False)

    has_non_specialized_asr_edit = False
    for r_tok, h_tok in aligned:
        if r_tok == h_tok:
            continue
        r_neg = r_tok is not None and is_negation_token(r_tok)
        h_neg = h_tok is not None and is_negation_token(h_tok)
        r_num = r_tok is not None and is_number_token(r_tok)
        h_num = h_tok is not None and is_number_token(h_tok)
        r_name = r_tok is not None and strip_token_punct(r_tok).lower() in ref_names

        if r_neg or h_neg:
            categories.add("negations")
        if r_num or h_num:
            categories.add("numbers")
        if r_name:
            categories.add("names")
        if not (r_neg or h_neg or r_num or h_num or r_name):
            has_non_specialized_asr_edit = True

    # Check currency/number formatting mismatches even when alpha_num words matched.
    ref_num_cs = [t for t in ref_cs if is_number_token(t)]
    hyp_num_cs = [t for t in hyp_cs if is_number_token(t)]
    if ref_num_cs != hyp_num_cs:
        categories.add("numbers")

    # Check casing differences on matched words (separating name casing vs general casing).
    if len(ref_cs) == len(hyp_cs):
        for r_tok, h_tok in zip(ref_cs, hyp_cs):
            if r_tok.lower() == h_tok.lower() and r_tok != h_tok:
                if strip_token_punct(r_tok).lower() in ref_names:
                    categories.add("names")
                categories.add("casing")
    else:
        # Align case-insensitively and inspect matched pairs for casing diffs.
        ref_cs_idx = 0
        hyp_cs_idx = 0
        for r_tok, h_tok in aligned:
            r_orig = ref_cs[ref_cs_idx] if r_tok is not None and ref_cs_idx < len(ref_cs) else None
            h_orig = hyp_cs[hyp_cs_idx] if h_tok is not None and hyp_cs_idx < len(hyp_cs) else None
            if r_tok is not None:
                ref_cs_idx += 1
            if h_tok is not None:
                hyp_cs_idx += 1
            if r_tok is not None and h_tok is not None and r_tok == h_tok and r_orig != h_orig:
                if strip_token_punct(r_tok).lower() in ref_names:
                    categories.add("names")
                categories.add("casing")

    if word_edits > 0 and (has_non_specialized_asr_edit or blank_output):
        categories.add("asr_word_edits")

    # Fallback: if text still differs (e.g. hyphenation or spacing inside compound), mark punctuation or asr_word_edits.
    if not categories:
        if ref_norm.lower() == hyp_norm.lower():
            categories.add("casing")
        else:
            categories.add("punctuation")

    # Deterministic severity order for single primary category attribution.
    severity = ("negations", "asr_word_edits", "numbers", "names", "punctuation", "casing")
    primary = next((c for c in severity if c in categories), None)
    ordered_cats = tuple(c for c in ERROR_CATEGORIES if c in categories)

    return ClipScore(
        clip_id=spec.clip_id,
        speaker_id=spec.speaker_id,
        style=spec.style,
        ready_to_send=False,
        blank_output=blank_output,
        ref_word_count=len(ref_words_ci),
        word_edits=word_edits,
        char_edits=char_edits,
        missed_question=missed_q,
        false_question=false_q,
        categories=ordered_cats,
        primary_category=primary,
    )


def load_manifest(path: Path) -> list[ClipSpec]:
    specs: list[ClipSpec] = []
    seen_ids: set[str] = set()
    with path.open("r", encoding="utf-8") as fh:
        for lineno, raw in enumerate(fh, start=1):
            line = raw.strip()
            if not line:
                continue
            row = json.loads(line)
            clip_id = str(row["clip_id"]).strip()
            if not clip_id or clip_id in seen_ids:
                raise ValueError(f"{path}:{lineno}: missing or duplicate clip_id {clip_id!r}")
            seen_ids.add(clip_id)
            style = str(row.get("style", "")).strip().lower()
            if style not in ALLOWED_STYLES:
                raise ValueError(f"{path}:{lineno}: style must be one of {sorted(ALLOWED_STYLES)}, got {style!r}")
            lic = str(row.get("license", "")).strip().upper()
            if lic not in ALLOWED_LICENSES:
                raise ValueError(
                    f"{path}:{lineno}: clip {clip_id} has disallowed license {lic!r}; "
                    f"only public CC0/CC-BY licenses {sorted(ALLOWED_LICENSES)} are permitted"
                )
            speaker_id = str(row["speaker_id"]).strip()
            reference = str(row["reference"]).strip()
            if not speaker_id or not reference:
                raise ValueError(f"{path}:{lineno}: speaker_id and reference must be non-empty")
            names = tuple(str(n) for n in row.get("names", []) if str(n).strip())
            specs.append(
                ClipSpec(
                    clip_id=clip_id,
                    speaker_id=speaker_id,
                    style=style,
                    license=lic,
                    reference=reference,
                    names=names,
                    audio_path=str(row.get("audio_path", "")),
                    audio_sha256=str(row.get("audio_sha256", "")),
                    source=str(row.get("source", "")),
                )
            )
    if not specs:
        raise ValueError(f"{path}: manifest contains zero clips")
    return specs


def load_predictions(path: Path) -> dict[str, str]:
    preds: dict[str, str] = {}
    with path.open("r", encoding="utf-8") as fh:
        for lineno, raw in enumerate(fh, start=1):
            line = raw.strip()
            if not line:
                continue
            row = json.loads(line)
            clip_id = str(row["clip_id"]).strip()
            if clip_id in preds:
                raise ValueError(f"{path}:{lineno}: duplicate prediction for {clip_id!r}")
            preds[clip_id] = str(row.get("text", ""))
    return preds


def speaker_bootstrap_ci(
    scores: list[ClipScore],
    metric_fn,
    *,
    draws: int = 5_000,
    seed: int = 20261227,
) -> tuple[float, float, float]:
    """Equal-speaker-weight point estimate and 95% bootstrap CI over speakers."""
    by_speaker: dict[str, list[ClipScore]] = defaultdict(list)
    for sc in scores:
        by_speaker[sc.speaker_id].append(sc)
    speakers = sorted(by_speaker.keys())
    if not speakers:
        return (0.0, 0.0, 0.0)
    per_speaker = [metric_fn(by_speaker[sp]) for sp in speakers]
    point = sum(per_speaker) / len(per_speaker)
    if len(speakers) == 1 or draws <= 0:
        return (point, point, point)
    rng = random.Random(seed)
    n = len(per_speaker)
    samples: list[float] = []
    for _ in range(draws):
        total = 0.0
        for _ in range(n):
            total += per_speaker[rng.randrange(n)]
        samples.append(total / n)
    samples.sort()
    lo = samples[int(0.025 * (draws - 1))]
    hi = samples[int(0.975 * (draws - 1))]
    return (point, lo, hi)


def paired_speaker_bootstrap_delta_ci(
    scores_a: list[ClipScore],
    scores_b: list[ClipScore],
    metric_fn,
    *,
    draws: int = 5_000,
    seed: int = 20261227,
) -> tuple[float, float, float]:
    """Paired equal-speaker-weight delta (B - A) with 95% bootstrap CI."""
    by_sp_a: dict[str, list[ClipScore]] = defaultdict(list)
    by_sp_b: dict[str, list[ClipScore]] = defaultdict(list)
    for sc in scores_a:
        by_sp_a[sc.speaker_id].append(sc)
    for sc in scores_b:
        by_sp_b[sc.speaker_id].append(sc)
    speakers = sorted(set(by_sp_a.keys()) & set(by_sp_b.keys()))
    if not speakers:
        return (0.0, 0.0, 0.0)
    deltas = [metric_fn(by_sp_b[sp]) - metric_fn(by_sp_a[sp]) for sp in speakers]
    point = sum(deltas) / len(deltas)
    if len(speakers) == 1 or draws <= 0:
        return (point, point, point)
    rng = random.Random(seed)
    n = len(deltas)
    samples: list[float] = []
    for _ in range(draws):
        total = 0.0
        for _ in range(n):
            total += deltas[rng.randrange(n)]
        samples.append(total / n)
    samples.sort()
    lo = samples[int(0.025 * (draws - 1))]
    hi = samples[int(0.975 * (draws - 1))]
    return (point, lo, hi)


def _ready_rate(items: list[ClipScore]) -> float:
    return sum(1 for x in items if x.ready_to_send) / len(items) if items else 0.0


def _wer(items: list[ClipScore]) -> float:
    words = sum(x.ref_word_count for x in items)
    edits = sum(x.word_edits for x in items)
    return edits / words if words > 0 else 0.0


def _cat_rate(cat: str):
    return lambda items: (sum(1 for x in items if cat in x.categories) / len(items)) if items else 0.0


def summarize_scores(
    scores: list[ClipScore],
    *,
    draws: int = 5_000,
    seed: int = 20261227,
) -> dict[str, Any]:
    n = len(scores)
    speakers = sorted({s.speaker_id for s in scores})
    ready_n = sum(1 for s in scores if s.ready_to_send)
    blank_n = sum(1 for s in scores if s.blank_output)
    total_words = sum(s.ref_word_count for s in scores)
    total_word_edits = sum(s.word_edits for s in scores)
    total_char_edits = sum(s.char_edits for s in scores)
    missed_q = sum(1 for s in scores if s.missed_question)
    false_q = sum(1 for s in scores if s.false_question)

    rts_sp = speaker_bootstrap_ci(scores, _ready_rate, draws=draws, seed=seed)
    wer_sp = speaker_bootstrap_ci(scores, _wer, draws=draws, seed=seed)

    by_category: dict[str, dict[str, Any]] = {}
    primary_counts = Counter(s.primary_category for s in scores if s.primary_category is not None)
    for cat in ERROR_CATEGORIES:
        cnt = sum(1 for s in scores if cat in s.categories)
        sp_ci = speaker_bootstrap_ci(scores, _cat_rate(cat), draws=draws, seed=seed)
        by_category[cat] = {
            "clips_with_error": cnt,
            "clip_rate": cnt / n if n else 0.0,
            "primary_clips": primary_counts[cat],
            "speaker_mean_rate": sp_ci[0],
            "speaker_ci95": [sp_ci[1], sp_ci[2]],
        }

    by_style: dict[str, dict[str, Any]] = {}
    for style in ("read", "spontaneous"):
        sub = [s for s in scores if s.style == style]
        if not sub:
            continue
        sub_rts = speaker_bootstrap_ci(sub, _ready_rate, draws=draws, seed=seed)
        sub_wer = speaker_bootstrap_ci(sub, _wer, draws=draws, seed=seed)
        by_style[style] = {
            "clips": len(sub),
            "speakers": len({s.speaker_id for s in sub}),
            "ready_to_send_clips": sum(1 for s in sub if s.ready_to_send),
            "ready_to_send_clip_rate": sum(1 for s in sub if s.ready_to_send) / len(sub),
            "ready_to_send_speaker_mean": sub_rts[0],
            "ready_to_send_ci95": [sub_rts[1], sub_rts[2]],
            "wer_speaker_mean": sub_wer[0],
            "wer_ci95": [sub_wer[1], sub_wer[2]],
        }

    return {
        "clips": n,
        "speakers": len(speakers),
        "ready_to_send_clips": ready_n,
        "ready_to_send_clip_rate": ready_n / n if n else 0.0,
        "ready_to_send_speaker_mean": rts_sp[0],
        "ready_to_send_ci95": [rts_sp[1], rts_sp[2]],
        "wer_micro": total_word_edits / total_words if total_words else 0.0,
        "wer_speaker_mean": wer_sp[0],
        "wer_ci95": [wer_sp[1], wer_sp[2]],
        "char_edits_total": total_char_edits,
        "blank_outputs": blank_n,
        "missed_questions": missed_q,
        "false_questions": false_q,
        "error_categories": by_category,
        "by_style": by_style,
    }


def compare_systems(
    specs: list[ClipSpec],
    preds_a: dict[str, str],
    preds_b: dict[str, str],
    *,
    name_a: str,
    name_b: str,
    blind: bool = False,
    draws: int = 5_000,
    seed: int = 20261227,
) -> tuple[dict[str, Any], dict[str, str]]:
    missing_a = [s.clip_id for s in specs if s.clip_id not in preds_a]
    missing_b = [s.clip_id for s in specs if s.clip_id not in preds_b]
    if missing_a or missing_b:
        raise ValueError(f"missing predictions: A={missing_a[:5]} B={missing_b[:5]}")

    scores_a = [score_clip(s, preds_a[s.clip_id]) for s in specs]
    scores_b = [score_clip(s, preds_b[s.clip_id]) for s in specs]

    rng = random.Random(seed)
    swap = blind and bool(rng.randint(0, 1))
    if swap:
        left_label, right_label = "System_X", "System_Y"
        left_scores, right_scores = scores_b, scores_a
        blind_key = {"System_X": name_b, "System_Y": name_a}
    elif blind:
        left_label, right_label = "System_X", "System_Y"
        left_scores, right_scores = scores_a, scores_b
        blind_key = {"System_X": name_a, "System_Y": name_b}
    else:
        left_label, right_label = name_a, name_b
        left_scores, right_scores = scores_a, scores_b
        blind_key = {name_a: name_a, name_b: name_b}

    sum_left = summarize_scores(left_scores, draws=draws, seed=seed)
    sum_right = summarize_scores(right_scores, draws=draws, seed=seed)

    rts_delta = paired_speaker_bootstrap_delta_ci(
        left_scores, right_scores, _ready_rate, draws=draws, seed=seed
    )
    wer_delta = paired_speaker_bootstrap_delta_ci(
        left_scores, right_scores, _wer, draws=draws, seed=seed
    )

    fixed = sum(1 for a, b in zip(left_scores, right_scores) if (not a.ready_to_send) and b.ready_to_send)
    broken = sum(1 for a, b in zip(left_scores, right_scores) if a.ready_to_send and (not b.ready_to_send))
    both_ready = sum(1 for a, b in zip(left_scores, right_scores) if a.ready_to_send and b.ready_to_send)
    both_need_edits = sum(
        1 for a, b in zip(left_scores, right_scores) if (not a.ready_to_send) and (not b.ready_to_send)
    )

    cat_deltas: dict[str, dict[str, Any]] = {}
    for cat in ERROR_CATEGORIES:
        d = paired_speaker_bootstrap_delta_ci(
            left_scores, right_scores, _cat_rate(cat), draws=draws, seed=seed
        )
        cat_deltas[cat] = {"delta_speaker_mean": d[0], "ci95": [d[1], d[2]]}

    report = {
        "benchmark": "G-everyday-quiet-english",
        "blind": blind,
        "left_label": left_label,
        "right_label": right_label,
        "clips": len(specs),
        "speakers": len({s.speaker_id for s in specs}),
        "left": sum_left,
        "right": sum_right,
        "delta_right_minus_left": {
            "ready_to_send_speaker_mean": rts_delta[0],
            "ready_to_send_ci95": [rts_delta[1], rts_delta[2]],
            "wer_speaker_mean": wer_delta[0],
            "wer_ci95": [wer_delta[1], wer_delta[2]],
            "fixed_clips": fixed,
            "broken_clips": broken,
            "both_ready_clips": both_ready,
            "both_need_edits_clips": both_need_edits,
            "error_categories": cat_deltas,
        },
    }
    return report, blind_key


def format_markdown_report(report: dict[str, Any]) -> str:
    l_name = report["left_label"]
    r_name = report["right_label"]
    left = report["left"]
    right = report["right"]
    delta = report["delta_right_minus_left"]

    def pct(v: float) -> str:
        return f"{v * 100:.2f}%"

    def pp(v: float) -> str:
        return f"{v * 100:+.2f} pp"

    lines = [
        f"# G-everyday Quiet-English Ready-to-Send Report ({l_name} vs {r_name})",
        "",
        f"- Clips: **{report['clips']}** across **{report['speakers']}** speakers (blind={report['blind']})",
        f"- **{l_name}** ready-to-send (speaker mean): **{pct(left['ready_to_send_speaker_mean'])}** "
        f"[{pct(left['ready_to_send_ci95'][0])}, {pct(left['ready_to_send_ci95'][1])}]",
        f"- **{r_name}** ready-to-send (speaker mean): **{pct(right['ready_to_send_speaker_mean'])}** "
        f"[{pct(right['ready_to_send_ci95'][0])}, {pct(right['ready_to_send_ci95'][1])}]",
        f"- **Delta ({r_name} − {l_name})**: **{pp(delta['ready_to_send_speaker_mean'])}** "
        f"[{pp(delta['ready_to_send_ci95'][0])}, {pp(delta['ready_to_send_ci95'][1])}] "
        f"(fixed={delta['fixed_clips']}, broken={delta['broken_clips']})",
        "",
        "## Breakdown by Error Category",
        "",
        f"| Category | {l_name} clips (%) | {r_name} clips (%) | Delta ({r_name} − {l_name}) [95% CI] |",
        "|---|---:|---:|---:|",
    ]
    for cat in ERROR_CATEGORIES:
        lc = left["error_categories"][cat]
        rc = right["error_categories"][cat]
        dc = delta["error_categories"][cat]
        lines.append(
            f"| `{cat}` | {lc['clips_with_error']} ({pct(lc['clip_rate'])}) "
            f"| {rc['clips_with_error']} ({pct(rc['clip_rate'])}) "
            f"| {pp(dc['delta_speaker_mean'])} [{pp(dc['ci95'][0])}, {pp(dc['ci95'][1])}] |"
        )
    lines.extend(
        [
            "",
            "## Secondary Diagnostics",
            "",
            f"- WER (speaker mean): {l_name} {pct(left['wer_speaker_mean'])} -> {r_name} {pct(right['wer_speaker_mean'])} "
            f"({pp(delta['wer_speaker_mean'])} [{pp(delta['wer_ci95'][0])}, {pp(delta['wer_ci95'][1])}])",
            f"- Missed questions: {left['missed_questions']} -> {right['missed_questions']} | "
            f"False questions: {left['false_questions']} -> {right['false_questions']}",
            f"- Blank outputs: {left['blank_outputs']} -> {right['blank_outputs']}",
        ]
    )
    return "\n".join(lines) + "\n"


def write_blind_sheet(
    specs: list[ClipSpec],
    preds_a: dict[str, str],
    preds_b: dict[str, str],
    *,
    name_a: str,
    name_b: str,
    sheet_path: Path,
    key_path: Path,
    seed: int = 20261227,
) -> None:
    """Generates a per-clip randomized blind human review CSV + sealed unblinding key."""
    rng = random.Random(seed)
    key_rows: list[dict[str, str]] = []
    with sheet_path.open("w", encoding="utf-8", newline="") as fh:
        writer = csv.writer(fh)
        writer.writerow(["clip_id", "style", "reference", "candidate_1", "candidate_2", "ready_1", "ready_2", "notes"])
        for spec in specs:
            a_text = normalize_whitespace(preds_a[spec.clip_id])
            b_text = normalize_whitespace(preds_b[spec.clip_id])
            if rng.randint(0, 1) == 0:
                c1, c2 = a_text, b_text
                key_rows.append({"clip_id": spec.clip_id, "candidate_1": name_a, "candidate_2": name_b})
            else:
                c1, c2 = b_text, a_text
                key_rows.append({"clip_id": spec.clip_id, "candidate_1": name_b, "candidate_2": name_a})
            writer.writerow([spec.clip_id, spec.style, spec.reference, c1, c2, "", "", ""])
    key_bytes = (json.dumps({"seed": seed, "clips": key_rows}, indent=2) + "\n").encode("utf-8")
    key_path.write_bytes(key_bytes)


def run_self_test() -> int:
    # 1. Exact ready-to-send match (including smart-quote normalization).
    spec_ok = ClipSpec("c1", "sp1", "read", "CC0-1.0", "Meet Sarah at 3:30 PM tomorrow.")
    sc_ok = score_clip(spec_ok, "Meet Sarah at 3:30 PM tomorrow.")
    assert sc_ok.ready_to_send and sc_ok.categories == () and sc_ok.word_edits == 0

    # 2. Punctuation only (missed question mark).
    spec_q = ClipSpec("c2", "sp1", "spontaneous", "CC-BY-4.0", "Did you send the invoice?")
    sc_q = score_clip(spec_q, "Did you send the invoice.")
    assert not sc_q.ready_to_send
    assert sc_q.missed_question and not sc_q.false_question
    assert sc_q.categories == ("punctuation",) and sc_q.primary_category == "punctuation"

    # 3. Casing only.
    spec_case = ClipSpec("c3", "sp2", "read", "CC0-1.0", "I will check the build.")
    sc_case = score_clip(spec_case, "i will check the build.")
    assert sc_case.categories == ("casing",) and sc_case.primary_category == "casing"

    # 4. Numbers & currency mismatch ($30 vs €30).
    spec_num = ClipSpec("c4", "sp2", "spontaneous", "CC-BY-4.0", "An extra €30 only if needed.")
    sc_num = score_clip(spec_num, "An extra $30 only if needed.")
    assert "numbers" in sc_num.categories and sc_num.primary_category == "numbers"

    # 5. Names error (misspelled proper noun).
    spec_name = ClipSpec("c5", "sp3", "read", "CC0-1.0", "Ask Pavel about the schedule.", names=("Pavel",))
    sc_name = score_clip(spec_name, "Ask Paul about the schedule.")
    assert "names" in sc_name.categories and sc_name.primary_category == "names"

    # 6. Negation flip (dropped 'not' -> highest severity).
    spec_neg = ClipSpec("c6", "sp3", "spontaneous", "CC-BY-4.0", "Do not print the posters today.")
    sc_neg = score_clip(spec_neg, "Print the posters today.")
    assert "negations" in sc_neg.categories and sc_neg.primary_category == "negations"

    # 7. ASR word edit.
    spec_asr = ClipSpec("c7", "sp4", "read", "CC0-1.0", "The ferry docks at noon.")
    sc_asr = score_clip(spec_asr, "The fairy docks at noon.")
    assert "asr_word_edits" in sc_asr.categories and sc_asr.primary_category == "asr_word_edits"

    # 8. Paired blind comparison (0.70.2 vs 0.70.3) with bootstrap CI.
    specs = [spec_ok, spec_q, spec_case, spec_num, spec_name, spec_neg, spec_asr]
    preds_0702 = {
        "c1": "Meet Sarah at 3:30 PM tomorrow.",
        "c2": "Did you send the invoice.",
        "c3": "i will check the build.",
        "c4": "An extra $30 only if needed.",
        "c5": "Ask Paul about the schedule.",
        "c6": "Print the posters today.",
        "c7": "The fairy docks at noon.",
    }
    preds_0703 = {
        "c1": "Meet Sarah at 3:30 PM tomorrow.",
        "c2": "Did you send the invoice?",
        "c3": "I will check the build.",
        "c4": "An extra €30 only if needed.",
        "c5": "Ask Pavel about the schedule.",
        "c6": "Do not print the posters today.",
        "c7": "The ferry docks at noon.",
    }
    report, key = compare_systems(
        specs,
        preds_0702,
        preds_0703,
        name_a="0.70.2",
        name_b="0.70.3",
        blind=False,
        draws=500,
        seed=42,
    )
    assert key == {"0.70.2": "0.70.2", "0.70.3": "0.70.3"}
    assert report["right"]["ready_to_send_clips"] == 7
    assert report["left"]["ready_to_send_clips"] == 1
    assert report["delta_right_minus_left"]["fixed_clips"] == 6
    assert report["delta_right_minus_left"]["broken_clips"] == 0

    blind_report, blind_key = compare_systems(
        specs,
        preds_0702,
        preds_0703,
        name_a="0.70.2",
        name_b="0.70.3",
        blind=True,
        draws=200,
        seed=42,
    )
    assert set(blind_key.keys()) == {"System_X", "System_Y"}
    assert set(blind_key.values()) == {"0.70.2", "0.70.3"}
    md = format_markdown_report(blind_report)
    assert "0.70.2" not in md and "0.70.3" not in md

    print("eval_ready_to_send.py self-test: PASS (8/8 checks)")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="G-everyday blind quiet-English ready-to-send evaluator (CC0/CC-BY only)."
    )
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_score = sub.add_parser("score", help="Score one predictions JSONL against a CC0/CC-BY manifest.")
    p_score.add_argument("--manifest", type=Path, required=True)
    p_score.add_argument("--predictions", type=Path, required=True)
    p_score.add_argument("--label", default="system")
    p_score.add_argument("--draws", type=int, default=5_000)
    p_score.add_argument("--seed", type=int, default=20261227)
    p_score.add_argument("--out-json", type=Path)

    p_cmp = sub.add_parser("compare", help="Compare two systems (e.g. 0.70.2 vs 0.70.3) with paired bootstrap CIs.")
    p_cmp.add_argument("--manifest", type=Path, required=True)
    p_cmp.add_argument("--system-a", type=Path, required=True)
    p_cmp.add_argument("--system-b", type=Path, required=True)
    p_cmp.add_argument("--name-a", default="0.70.2")
    p_cmp.add_argument("--name-b", default="0.70.3")
    p_cmp.add_argument("--blind", action="store_true", help="Mask system names as System_X / System_Y.")
    p_cmp.add_argument("--blind-key-out", type=Path, help="Separate path for sealed unblinding key.")
    p_cmp.add_argument("--draws", type=int, default=5_000)
    p_cmp.add_argument("--seed", type=int, default=20261227)
    p_cmp.add_argument("--out-json", type=Path)
    p_cmp.add_argument("--out-md", type=Path)

    p_sheet = sub.add_parser("make-blind-sheet", help="Create per-clip randomized blind human review CSV.")
    p_sheet.add_argument("--manifest", type=Path, required=True)
    p_sheet.add_argument("--system-a", type=Path, required=True)
    p_sheet.add_argument("--system-b", type=Path, required=True)
    p_sheet.add_argument("--name-a", default="0.70.2")
    p_sheet.add_argument("--name-b", default="0.70.3")
    p_sheet.add_argument("--out-csv", type=Path, required=True)
    p_sheet.add_argument("--key-out", type=Path, required=True)
    p_sheet.add_argument("--seed", type=int, default=20261227)

    sub.add_parser("self-test", help="Run built-in unit tests.")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if args.cmd == "self-test":
        return run_self_test()

    specs = load_manifest(args.manifest)
    manifest_sha256 = hashlib.sha256(args.manifest.read_bytes()).hexdigest()

    if args.cmd == "score":
        preds = load_predictions(args.predictions)
        missing = [s.clip_id for s in specs if s.clip_id not in preds]
        if missing:
            raise SystemExit(f"missing predictions for {len(missing)} clips (first: {missing[:5]})")
        scores = [score_clip(s, preds[s.clip_id]) for s in specs]
        summary = summarize_scores(scores, draws=args.draws, seed=args.seed)
        payload = {
            "benchmark": "G-everyday-quiet-english",
            "label": args.label,
            "manifest_sha256": manifest_sha256,
            "summary": summary,
            "clips": [asdict(sc) for sc in scores],
        }
        rendered = json.dumps(payload, indent=2) + "\n"
        if args.out_json:
            args.out_json.write_text(rendered, encoding="utf-8")
        else:
            sys.stdout.write(rendered)
        return 0

    if args.cmd == "compare":
        preds_a = load_predictions(args.system_a)
        preds_b = load_predictions(args.system_b)
        report, key = compare_systems(
            specs,
            preds_a,
            preds_b,
            name_a=args.name_a,
            name_b=args.name_b,
            blind=args.blind,
            draws=args.draws,
            seed=args.seed,
        )
        report["manifest_sha256"] = manifest_sha256
        md = format_markdown_report(report)
        if args.out_json:
            args.out_json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        if args.out_md:
            args.out_md.write_text(md, encoding="utf-8")
        if args.blind:
            if not args.blind_key_out:
                raise SystemExit("--blind requires --blind-key-out so the unblinding key stays separate")
            args.blind_key_out.write_text(json.dumps(key, indent=2) + "\n", encoding="utf-8")
        sys.stdout.write(md)
        return 0

    if args.cmd == "make-blind-sheet":
        preds_a = load_predictions(args.system_a)
        preds_b = load_predictions(args.system_b)
        write_blind_sheet(
            specs,
            preds_a,
            preds_b,
            name_a=args.name_a,
            name_b=args.name_b,
            sheet_path=args.out_csv,
            key_path=args.key_out,
            seed=args.seed,
        )
        return 0

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
