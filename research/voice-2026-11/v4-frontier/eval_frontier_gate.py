"""Automated pre-ship Frontier Model Evaluation Gate (`eval_frontier_gate.py`).

Enforces every quality, script-purity, Voice Lock, Whisper loudness, code-switching, and
Nano resource gate before a checkpoint can ship:
  1. **Word Error Rate (WER) with grouped bootstrap 95% confidence intervals** (speaker/group
     resampling following `EVAL.md` and `train/trials/intervals.py`).
  2. **Wrong-alphabet / stray-script gate (MANDATORY)**: catches Greek-in-English (`yodas2_el`
     regression), Cyrillic-in-English, and unexpected foreign-script characters automatically.
  3. **Code-switching Latin-preservation score**: verifies English technical terms inside
     Russian/EU utterances remain in Latin script rather than being transliterated or dropped.
  4. **Voice Lock blank-rate & stranger-leak-per-minute gate**: guards against silence/stranger
     hallucination regressions (e.g., Voice 5.1's 2,203 stray Russian words).
  5. **Whisper quiet-speech degradation delta**: measures WER jump between clean speech and
     `-20` to `-35 dB` quiet/whisper clips (plus optional pre-recognition gain normalization delta).
  6. **Nano `<45 MB` GGUF disk & `<50 MB` iOS keyboard RAM ceiling assertion**.

Pure Python + NumPy; zero external services or network access.
"""
from __future__ import annotations

import argparse
import json
import random
import re
import unicodedata
from dataclasses import asdict, dataclass, field
from typing import Any

try:
    from .distill_nano import (
        NANO_IOS_KEYBOARD_RAM_CEILING_MB,
        NANO_MAX_DISK_MB,
        NanoFastConformerSpec,
        calculate_nano_budget,
    )
except ImportError:
    from distill_nano import (
        NANO_IOS_KEYBOARD_RAM_CEILING_MB,
        NANO_MAX_DISK_MB,
        NanoFastConformerSpec,
        calculate_nano_budget,
    )

DEFAULT_BOOTSTRAP_DRAWS = 1000
DEFAULT_SEED = 20261221

_PUNCT_RE = re.compile(r"[^\w\s]", flags=re.UNICODE)
_LATIN_TOKEN_RE = re.compile(r"[A-Za-z][A-Za-z0-9._+-]*")


# ---------------------------------------------------------------------------
# Text Normalization & Levenshtein Word Alignment
# ---------------------------------------------------------------------------

def normalize_text(text: str) -> list[str]:
    """Lowercase, strip punctuation, normalize ё->е, and split into word tokens."""
    t = unicodedata.normalize("NFKC", text or "").lower().replace("ё", "е")
    t = _PUNCT_RE.sub(" ", t)
    return [tok for tok in t.split() if tok]


def word_edit_counts(reference: str, hypothesis: str) -> dict[str, int]:
    """Exact word-level Levenshtein alignment returning errors and reference word count."""
    ref = normalize_text(reference)
    hyp = normalize_text(hypothesis)
    m, n = len(ref), len(hyp)
    if m == 0:
        return {"errors": n, "ref_words": 0, "hyp_words": n}
    if n == 0:
        return {"errors": m, "ref_words": m, "hyp_words": 0}

    prev = list(range(n + 1))
    curr = [0] * (n + 1)
    for i in range(1, m + 1):
        curr[0] = i
        r_tok = ref[i - 1]
        for j in range(1, n + 1):
            cost = 0 if r_tok == hyp[j - 1] else 1
            curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
        prev, curr = curr, prev
    return {"errors": prev[n], "ref_words": m, "hyp_words": n}


# ---------------------------------------------------------------------------
# 1. WER with Grouped Bootstrap 95% Confidence Intervals
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class EvalClip:
    clip_id: str
    language: str
    reference: str
    hypothesis: str
    group: str = ""  # speaker or recording ID for grouped bootstrap
    duration_s: float = 3.0
    expected_latin_terms: tuple[str, ...] = ()


@dataclass(frozen=True)
class WerIntervalResult:
    wer: float
    ci_low: float
    ci_high: float
    total_errors: int
    total_ref_words: int
    n_clips: int
    n_groups: int


def compute_wer_with_ci(
    clips: list[EvalClip],
    *,
    draws: int = DEFAULT_BOOTSTRAP_DRAWS,
    seed: int = DEFAULT_SEED,
) -> WerIntervalResult:
    """Compute corpus WER and 95% grouped bootstrap confidence interval."""
    if not clips:
        raise ValueError("clips must not be empty")

    group_totals: dict[str, list[int]] = {}
    total_err = 0
    total_ref = 0
    for clip in clips:
        c = word_edit_counts(clip.reference, clip.hypothesis)
        total_err += c["errors"]
        total_ref += c["ref_words"]
        key = clip.group or clip.clip_id
        if key not in group_totals:
            group_totals[key] = [0, 0]
        group_totals[key][0] += c["errors"]
        group_totals[key][1] += c["ref_words"]

    groups = list(group_totals.values())
    point = total_err / total_ref if total_ref > 0 else 0.0

    rng = random.Random(seed)
    n_g = len(groups)
    samples: list[float] = []
    for _ in range(draws):
        e_sum = 0
        w_sum = 0
        for _ in range(n_g):
            e, w = groups[rng.randrange(n_g)]
            e_sum += e
            w_sum += w
        if w_sum > 0:
            samples.append(e_sum / w_sum)

    if samples:
        samples.sort()
        ci_low = samples[int(0.025 * (len(samples) - 1))]
        ci_high = samples[int(0.975 * (len(samples) - 1))]
    else:
        ci_low = ci_high = point

    return WerIntervalResult(
        wer=round(point, 6),
        ci_low=round(ci_low, 6),
        ci_high=round(ci_high, 6),
        total_errors=total_err,
        total_ref_words=total_ref,
        n_clips=len(clips),
        n_groups=n_g,
    )


# ---------------------------------------------------------------------------
# 2. Wrong-Alphabet / Stray-Script Gate (MANDATORY)
# ---------------------------------------------------------------------------

ALLOWED_SCRIPTS_BY_LANGUAGE: dict[str, frozenset[str]] = {
    "en": frozenset({"LATIN"}),
    "de": frozenset({"LATIN"}),
    "fr": frozenset({"LATIN"}),
    "es": frozenset({"LATIN"}),
    "it": frozenset({"LATIN"}),
    "pt": frozenset({"LATIN"}),
    "ru": frozenset({"CYRILLIC", "LATIN"}),
    "ru_pure": frozenset({"CYRILLIC"}),
    "ru-en": frozenset({"CYRILLIC", "LATIN"}),
    "uk": frozenset({"CYRILLIC", "LATIN"}),
    "el": frozenset({"GREEK", "LATIN"}),
    "he": frozenset({"HEBREW", "LATIN"}),
    "ar": frozenset({"ARABIC", "LATIN"}),
    "zh": frozenset({"CJK", "LATIN"}),
    "ja": frozenset({"CJK", "HIRAGANA", "KATAKANA", "LATIN"}),
    "ko": frozenset({"HANGUL", "LATIN"}),
    "hi": frozenset({"DEVANAGARI", "LATIN"}),
    "hi-en": frozenset({"DEVANAGARI", "LATIN"}),
}


def classify_char_script(ch: str) -> str | None:
    """Return script family for an alphabetic Unicode character, or None for neutral symbols."""
    if not ch.isalpha():
        return None
    cp = ord(ch)
    if (0x0041 <= cp <= 0x024F) or (0x1E00 <= cp <= 0x1EFF):
        return "LATIN"
    if (0x0370 <= cp <= 0x03FF) or (0x1F00 <= cp <= 0x1FFF):
        return "GREEK"
    if 0x0400 <= cp <= 0x052F:
        return "CYRILLIC"
    if 0x0590 <= cp <= 0x05FF:
        return "HEBREW"
    if (0x0600 <= cp <= 0x06FF) or (0x0750 <= cp <= 0x077F):
        return "ARABIC"
    if 0x0900 <= cp <= 0x097F:
        return "DEVANAGARI"
    if 0x3040 <= cp <= 0x309F:
        return "HIRAGANA"
    if 0x30A0 <= cp <= 0x30FF:
        return "KATAKANA"
    if (0xAC00 <= cp <= 0xD7AF) or (0x1100 <= cp <= 0x11FF):
        return "HANGUL"
    if (0x4E00 <= cp <= 0x9FFF) or (0x3400 <= cp <= 0x4DBF):
        return "CJK"
    name = unicodedata.name(ch, "OTHER")
    for family in ("LATIN", "GREEK", "CYRILLIC", "HEBREW", "ARABIC", "DEVANAGARI", "CJK", "HANGUL"):
        if family in name:
            return family
    return "OTHER"


def check_wrong_alphabet(
    clips: list[EvalClip],
    *,
    max_stray_chars: int = 0,
) -> dict[str, Any]:
    """Detect stray-script characters (e.g., Greek in English or Cyrillic in English)."""
    stray_chars = 0
    stray_clips = 0
    by_script: dict[str, int] = {}
    offenders: list[dict[str, Any]] = []

    for clip in clips:
        allowed = ALLOWED_SCRIPTS_BY_LANGUAGE.get(clip.language.lower())
        if allowed is None:
            raise ValueError(f"unknown language for script gate: '{clip.language}'")
        clip_bad: list[tuple[str, str]] = []
        for ch in clip.hypothesis:
            script = classify_char_script(ch)
            if script is not None and script not in allowed:
                clip_bad.append((ch, script))
                by_script[script] = by_script.get(script, 0) + 1
        if clip_bad:
            stray_clips += 1
            stray_chars += len(clip_bad)
            offenders.append(
                {
                    "clip_id": clip.clip_id,
                    "language": clip.language,
                    "stray_count": len(clip_bad),
                    "examples": [f"{c}({s})" for c, s in clip_bad[:8]],
                }
            )

    passed = stray_chars <= max_stray_chars
    return {
        "gate": "wrong_alphabet",
        "passed": passed,
        "stray_script_chars": stray_chars,
        "stray_script_clips": stray_clips,
        "max_allowed_chars": max_stray_chars,
        "by_script": by_script,
        "offenders": offenders,
    }


# ---------------------------------------------------------------------------
# 3. Code-Switching Latin-Preservation Gate
# ---------------------------------------------------------------------------

def check_code_switch_latin_preservation(
    clips: list[EvalClip],
    *,
    min_preservation: float = 0.95,
) -> dict[str, Any]:
    """Measure fraction of expected English/Latin technical terms preserved in Latin script."""
    expected_total = 0
    preserved_total = 0
    missed: list[dict[str, Any]] = []

    for clip in clips:
        terms = list(clip.expected_latin_terms)
        if not terms:
            # Automatically extract expected Latin terms from the reference text
            terms = [m.group(0) for m in _LATIN_TOKEN_RE.finditer(clip.reference)]
        if not terms:
            continue
        hyp_latin = {m.group(0).lower() for m in _LATIN_TOKEN_RE.finditer(clip.hypothesis)}
        clip_missed: list[str] = []
        for term in terms:
            expected_total += 1
            if term.lower() in hyp_latin:
                preserved_total += 1
            else:
                clip_missed.append(term)
        if clip_missed:
            missed.append({"clip_id": clip.clip_id, "missed_latin_terms": clip_missed})

    score = preserved_total / expected_total if expected_total > 0 else 1.0
    return {
        "gate": "code_switch_latin_preservation",
        "passed": expected_total > 0 and score >= min_preservation,
        "preservation_score": round(score, 4),
        "preserved_terms": preserved_total,
        "expected_terms": expected_total,
        "min_preservation": min_preservation,
        "missed": missed,
    }


# ---------------------------------------------------------------------------
# 4. Voice Lock Blank-Rate & Stranger-Leak-Per-Minute Gate
# ---------------------------------------------------------------------------

def check_voice_lock_gate(
    stranger_clips: list[EvalClip],
    *,
    min_blank_rate: float = 0.95,
    max_stranger_leak_wpm: float = 2.0,
) -> dict[str, Any]:
    """Evaluate Voice Lock silence/stranger-only rejection (blank rate & leaked words/min)."""
    if not stranger_clips:
        raise ValueError("stranger_clips must not be empty")

    blank_count = 0
    leaked_words = 0
    total_seconds = 0.0
    leaks: list[dict[str, Any]] = []

    for clip in stranger_clips:
        if clip.duration_s <= 0.0:
            raise ValueError(f"clip '{clip.clip_id}' duration_s must be > 0")
        total_seconds += clip.duration_s
        words = normalize_text(clip.hypothesis)
        if not words:
            blank_count += 1
        else:
            leaked_words += len(words)
            leaks.append({"clip_id": clip.clip_id, "leaked_words": len(words)})

    blank_rate = blank_count / len(stranger_clips)
    minutes = total_seconds / 60.0
    leak_wpm = leaked_words / minutes if minutes > 0 else 0.0
    passed = blank_rate >= min_blank_rate and leak_wpm <= max_stranger_leak_wpm
    return {
        "gate": "voice_lock",
        "passed": passed,
        "blank_rate": round(blank_rate, 4),
        "min_blank_rate": min_blank_rate,
        "stranger_leak_wpm": round(leak_wpm, 3),
        "max_stranger_leak_wpm": max_stranger_leak_wpm,
        "leaked_words": leaked_words,
        "total_minutes": round(minutes, 3),
        "n_clips": len(stranger_clips),
        "leaks": leaks,
    }


# ---------------------------------------------------------------------------
# 5. Whisper Quiet-Speech Degradation Gate
# ---------------------------------------------------------------------------

def check_whisper_degradation(
    clean_clips: list[EvalClip],
    whisper_clips: list[EvalClip],
    *,
    normalized_whisper_clips: list[EvalClip] | None = None,
    max_whisper_wer_delta: float = 0.035,
    draws: int = DEFAULT_BOOTSTRAP_DRAWS,
    seed: int = DEFAULT_SEED,
) -> dict[str, Any]:
    """Check WER jump on -20..-35 dB quiet/whisper clips vs clean clips."""
    clean_res = compute_wer_with_ci(clean_clips, draws=draws, seed=seed)
    whisper_res = compute_wer_with_ci(whisper_clips, draws=draws, seed=seed + 1)
    delta = whisper_res.wer - clean_res.wer

    out: dict[str, Any] = {
        "gate": "whisper_quiet_speech",
        "passed": delta <= max_whisper_wer_delta,
        "clean_wer": clean_res.wer,
        "clean_wer_ci": [clean_res.ci_low, clean_res.ci_high],
        "whisper_wer": whisper_res.wer,
        "whisper_wer_ci": [whisper_res.ci_low, whisper_res.ci_high],
        "wer_delta": round(delta, 6),
        "max_wer_delta": max_whisper_wer_delta,
    }
    if normalized_whisper_clips:
        norm_res = compute_wer_with_ci(normalized_whisper_clips, draws=draws, seed=seed + 2)
        out["normalized_whisper_wer"] = norm_res.wer
        out["normalized_wer_delta"] = round(norm_res.wer - clean_res.wer, 6)
    return out


# ---------------------------------------------------------------------------
# 6. Unified Frontier Pre-Ship Gate Runner
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class FrontierGateThresholds:
    max_clean_wer: float = 0.060
    max_stray_script_chars: int = 0
    min_code_switch_latin_preservation: float = 0.95
    min_voice_lock_blank_rate: float = 0.95
    max_voice_lock_stranger_leak_wpm: float = 2.0
    max_whisper_wer_delta: float = 0.035
    nano_max_disk_mb: float = NANO_MAX_DISK_MB
    nano_max_ram_mb: float = NANO_IOS_KEYBOARD_RAM_CEILING_MB


@dataclass(frozen=True)
class FrontierGateReport:
    passed: bool
    verdict: str
    gates: dict[str, dict[str, Any]]
    failures: tuple[str, ...]

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def evaluate_frontier_gate(
    *,
    clean_clips: list[EvalClip],
    code_switch_clips: list[EvalClip],
    stranger_clips: list[EvalClip],
    whisper_clips: list[EvalClip],
    normalized_whisper_clips: list[EvalClip] | None = None,
    nano_spec: NanoFastConformerSpec | None = None,
    thresholds: FrontierGateThresholds | None = None,
    bootstrap_draws: int = DEFAULT_BOOTSTRAP_DRAWS,
    seed: int = DEFAULT_SEED,
) -> FrontierGateReport:
    """Run all 6 frontier pre-ship gates and return a structured pass/fail report."""
    th = thresholds or FrontierGateThresholds()

    clean_wer = compute_wer_with_ci(clean_clips, draws=bootstrap_draws, seed=seed)
    clean_gate = {
        "gate": "clean_wer",
        "passed": clean_wer.wer <= th.max_clean_wer,
        "wer": clean_wer.wer,
        "ci_95": [clean_wer.ci_low, clean_wer.ci_high],
        "max_wer": th.max_clean_wer,
        "n_clips": clean_wer.n_clips,
        "n_groups": clean_wer.n_groups,
    }

    # Wrong-alphabet check runs across EVERY clip with a transcript
    all_script_clips = list(clean_clips) + list(code_switch_clips) + list(whisper_clips)
    script_gate = check_wrong_alphabet(all_script_clips, max_stray_chars=th.max_stray_script_chars)

    cs_gate = check_code_switch_latin_preservation(
        code_switch_clips, min_preservation=th.min_code_switch_latin_preservation
    )
    vl_gate = check_voice_lock_gate(
        stranger_clips,
        min_blank_rate=th.min_voice_lock_blank_rate,
        max_stranger_leak_wpm=th.max_voice_lock_stranger_leak_wpm,
    )
    whisper_gate = check_whisper_degradation(
        clean_clips,
        whisper_clips,
        normalized_whisper_clips=normalized_whisper_clips,
        max_whisper_wer_delta=th.max_whisper_wer_delta,
        draws=bootstrap_draws,
        seed=seed,
    )

    nano_report = calculate_nano_budget(
        nano_spec or NanoFastConformerSpec(),
        max_disk_mb=th.nano_max_disk_mb,
        max_ram_mb=th.nano_max_ram_mb,
    )
    nano_gate = {
        "gate": "nano_resource_budget",
        "passed": nano_report.passes_all,
        "total_params": nano_report.total_params,
        "disk_mb": nano_report.disk_mb,
        "max_disk_mb": th.nano_max_disk_mb,
        "peak_ram_mb_by_duration": {
            dur: info["peak_total_rss_mb"] for dur, info in nano_report.ram_by_duration.items()
        },
        "max_ram_mb": th.nano_max_ram_mb,
        "reasons": list(nano_report.reasons),
    }

    gates = {
        "clean_wer": clean_gate,
        "wrong_alphabet": script_gate,
        "code_switch": cs_gate,
        "voice_lock": vl_gate,
        "whisper_quiet_speech": whisper_gate,
        "nano_resource_budget": nano_gate,
    }
    failures = tuple(name for name, g in gates.items() if not g["passed"])
    passed = len(failures) == 0
    return FrontierGateReport(
        passed=passed,
        verdict="PASS" if passed else "FAIL",
        gates=gates,
        failures=failures,
    )


def _run_self_check() -> int:
    clean = [
        EvalClip("en-1", "en", "Open the pull request and run the benchmark suite", "Open the pull request and run the benchmark suite", group="spk1"),
        EvalClip("en-2", "en", "Audio stays local on your device without cloud servers", "Audio stays local on your device without cloud servers", group="spk2"),
        EvalClip("ru-1", "ru", "Запись остаётся локально на устройстве", "Запись остаётся локально на устройстве", group="spk3"),
    ]
    cs = [
        EvalClip("cs-1", "ru-en", "Запусти git rebase на ветке main", "Запусти git rebase на ветке main", group="spk3", expected_latin_terms=("git", "rebase", "main")),
        EvalClip("cs-2", "ru-en", "Собери GGUF модель FastConformer в PyTorch", "Собери GGUF модель FastConformer в PyTorch", group="spk4", expected_latin_terms=("GGUF", "FastConformer", "PyTorch")),
    ]
    stranger = [
        EvalClip(f"vl-{i}", "ru", "", "", group=f"room{i}", duration_s=12.0) for i in range(10)
    ]
    whisper = [
        EvalClip("w-1", "en", "Open the pull request and run the benchmark suite", "Open the pull request and run the benchmark suite", group="spk1"),
        EvalClip("w-2", "en", "Audio stays local on your device without cloud servers", "Audio stays local on your device without cloud servers", group="spk2"),
    ]
    report = evaluate_frontier_gate(
        clean_clips=clean,
        code_switch_clips=cs,
        stranger_clips=stranger,
        whisper_clips=whisper,
        bootstrap_draws=200,
    )
    print(json.dumps(report.to_dict(), indent=2, ensure_ascii=False))
    return 0 if report.passed else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="OpenRamble v4 Frontier Pre-Ship Evaluation Gate")
    parser.add_argument("--self-check", action="store_true", help="Run offline synthetic self-check")
    args = parser.parse_args()
    if args.self_check:
        return _run_self_check()
    parser.print_help()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
