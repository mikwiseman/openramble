#!/usr/bin/env python3
"""Reproducible Two-Conflicting-Appointments Voice Profile demo harness.

Builds 6 deterministic two-speaker overlapping mixes from two clean speakers (A and B)
across reversed loudness (+5 / 0 / -5 dB) and reversed start order (simultaneous,
A starts 1.0 s first, B starts 1.0 s first, and conflicting cues), plus an absent
third speaker (C). Runs native `ore-cli` offline on all 6 mixes x 4 profiles
(OFF, Profile A, Profile B, Profile C absent), scores exact keyword flip fidelity
(Name, Day, Time follow the enrolled speaker with zero crosstalk and <= 1 word on
absent Speaker C), and emits:

  - two_voices_report.json
  - two_voices_report.md
  - two_voices_demo.html (offline interactive page with <audio controls>)

No network access is used at any step.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import html
import json
import math
import os
import re
import shlex
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from build_benchmark import norm_text, read_wav_mono16k, rms, sha256_file, write_wav_mono16k  # noqa: E402
from spec import SAMPLE_RATE, validate_open_license  # noqa: E402

ORE_SPEAKER_MIN_SAMPLES = 5600  # 0.35 s at 16 kHz (engine/include/ore_speaker.h)
TARGET_SPEECH_RMS = 0.08
DEFAULT_SEED = 20261217

STOPWORDS = frozenset({
    "the", "and", "that", "this", "with", "from", "have", "were", "been", "they",
    "their", "there", "about", "would", "could", "should", "which", "where", "when",
    "what", "will", "your", "into", "over", "after", "before", "under", "between",
    "through", "during", "while", "because", "until", "than", "then", "also", "just",
    "only", "very", "more", "most", "some", "such", "each", "other", "here", "move",
    "meeting", "call", "please", "schedule", "appointment",
})

TIMING_RE = re.compile(
    r"load\s+(?P<load>[0-9.]+)\s+ms,\s+mel\s+(?P<mel>[0-9.]+),\s+"
    r"encode\s+(?P<encode>[0-9.]+),\s+decode\s+(?P<decode>[0-9.]+)\s+ms"
)


class SpeakerGuardError(ValueError):
    """Raised when the 3-distinct-speaker or non-leaky enrollment guard fails."""


@dataclass(frozen=True)
class MixSpec:
    index: int
    mix_id: str
    label: str
    axis: str
    snr_a_vs_b_db: float
    offset_a_s: float
    offset_b_s: float
    description: str


CANONICAL_MIXES: tuple[MixSpec, ...] = (
    MixSpec(
        index=1,
        mix_id="equal_0db_simultaneous",
        label="Equal loudness (0 dB), simultaneous",
        axis="baseline",
        snr_a_vs_b_db=0.0,
        offset_a_s=0.0,
        offset_b_s=0.0,
        description="Both speakers start together at equal volume (0 dB).",
    ),
    MixSpec(
        index=2,
        mix_id="a_louder_5db_simultaneous",
        label="A louder (+5 dB), simultaneous",
        axis="loudness",
        snr_a_vs_b_db=5.0,
        offset_a_s=0.0,
        offset_b_s=0.0,
        description="Speaker A is 5 dB louder than Speaker B with simultaneous start.",
    ),
    MixSpec(
        index=3,
        mix_id="b_louder_5db_simultaneous",
        label="B louder (+5 dB), simultaneous",
        axis="loudness",
        snr_a_vs_b_db=-5.0,
        offset_a_s=0.0,
        offset_b_s=0.0,
        description="Reversed loudness: Speaker B is 5 dB louder than Speaker A with simultaneous start.",
    ),
    MixSpec(
        index=4,
        mix_id="equal_0db_a_first_1s",
        label="Equal loudness (0 dB), A starts 1.0 s first",
        axis="start_order",
        snr_a_vs_b_db=0.0,
        offset_a_s=0.0,
        offset_b_s=1.0,
        description="Speaker A speaks alone for 1.0 s before Speaker B enters at equal volume.",
    ),
    MixSpec(
        index=5,
        mix_id="equal_0db_b_first_1s",
        label="Equal loudness (0 dB), B starts 1.0 s first",
        axis="start_order",
        snr_a_vs_b_db=0.0,
        offset_a_s=1.0,
        offset_b_s=0.0,
        description="Reversed start order: Speaker B speaks alone for 1.0 s before Speaker A enters at equal volume.",
    ),
    MixSpec(
        index=6,
        mix_id="b_louder_5db_a_first_1s",
        label="Conflicting cues: A starts 1.0 s first, B louder (+5 dB)",
        axis="conflict",
        snr_a_vs_b_db=-5.0,
        offset_a_s=0.0,
        offset_b_s=1.0,
        description="Speaker A leads in time by 1.0 s while Speaker B interrupts 5 dB louder.",
    ),
)

PROFILE_SPECS: tuple[tuple[str, str], ...] = (
    ("off", "Voice Profile OFF"),
    ("profile_a", "Profile A"),
    ("profile_b", "Profile B"),
    ("profile_c_absent", "Profile C (absent)"),
)


@dataclass(frozen=True)
class DemoInputs:
    speaker_a_id: str
    speaker_b_id: str
    speaker_c_id: str
    speaker_a_name: str
    speaker_b_name: str
    speaker_c_name: str
    speaker_a_wav: Path
    speaker_b_wav: Path
    enroll_a_wav: Path
    enroll_b_wav: Path
    enroll_c_wav: Path
    speaker_a_text: str
    speaker_b_text: str
    slots_a: dict[str, list[str]]
    slots_b: dict[str, list[str]]
    source_note: str = ""


def parse_slot_spec(raw: str, default_prefix: str = "Keyword") -> dict[str, list[str]]:
    """Parse slot specs like 'Name=Elena,Day=Tuesday,Time=three thirty|3 30' or 'Elena,Tuesday,three thirty'.

    Returns an ordered dict mapping slot name -> list of accepted raw phrase variants.
    """
    if not raw or not raw.strip():
        raise ValueError("Slot specification cannot be empty")
    slots: dict[str, list[str]] = {}
    items = [p.strip() for p in re.split(r"[,\n;]+", raw) if p.strip()]
    for idx, item in enumerate(items, start=1):
        if "=" in item:
            key, val = item.split("=", 1)
        elif ":" in item:
            key, val = item.split(":", 1)
        else:
            key, val = f"{default_prefix} {idx}", item
        key = key.strip()
        variants = [v.strip() for v in val.split("|") if v.strip()]
        if not key or not variants:
            raise ValueError(f"Invalid slot item {item!r}")
        if key in slots:
            raise ValueError(f"Duplicate slot name {key!r}")
        slots[key] = variants
    return slots


def validate_slot_disjointness(
    slots_a: dict[str, list[str]],
    slots_b: dict[str, list[str]],
) -> None:
    """Ensure every normalized slot phrase for Speaker A is disjoint from Speaker B."""
    if not slots_a or not slots_b:
        raise ValueError("Both Speaker A and Speaker B must declare at least one keyword slot")
    norm_a: dict[str, str] = {}
    for k, variants in slots_a.items():
        for v in variants:
            nv = norm_text(v)
            if not nv:
                raise ValueError(f"Speaker A slot {k!r} has empty normalized value from {v!r}")
            norm_a[nv] = k
    for k, variants in slots_b.items():
        for v in variants:
            nv = norm_text(v)
            if not nv:
                raise ValueError(f"Speaker B slot {k!r} has empty normalized value from {v!r}")
            if nv in norm_a:
                raise ValueError(
                    f"Slot keyword {nv!r} appears in both Speaker A ({norm_a[nv]!r}) and Speaker B ({k!r})"
                )


def extract_distinctive_slots(text_a: str, text_b: str, count: int = 3) -> tuple[dict[str, list[str]], dict[str, list[str]]]:
    """Deterministically extract `count` disjoint content keywords from two transcripts."""
    toks_a = norm_text(text_a).split()
    toks_b = norm_text(text_b).split()
    set_a = set(toks_a)
    set_b = set(toks_b)

    def _pick(tokens: list[str], other: set[str]) -> dict[str, list[str]]:
        unique: list[str] = []
        seen: set[str] = set()
        for tok in tokens:
            if tok in other or tok in seen:
                continue
            seen.add(tok)
            unique.append(tok)
        preferred = [t for t in unique if len(t) >= 4 and t not in STOPWORDS]
        fallback = [t for t in unique if t not in preferred]
        chosen = (preferred + fallback)[:count]
        if not chosen:
            raise ValueError("Cannot extract distinctive keywords: transcripts have no disjoint words")
        return {f"Keyword {i}": [w] for i, w in enumerate(chosen, start=1)}

    slots_a = _pick(toks_a, set_b)
    slots_b = _pick(toks_b, set_a)
    validate_slot_disjointness(slots_a, slots_b)
    return slots_a, slots_b


def validate_demo_inputs(inputs: DemoInputs) -> dict[str, dict[str, Any]]:
    """Enforce the 3-distinct-speaker guard and verify all 5 WAV files before mixing."""
    spk_ids = [inputs.speaker_a_id.strip(), inputs.speaker_b_id.strip(), inputs.speaker_c_id.strip()]
    if any(not s for s in spk_ids):
        raise SpeakerGuardError("All three speaker IDs (A, B, C) must be non-empty")
    if len(set(spk_ids)) != 3:
        raise SpeakerGuardError(
            f"Three distinct speakers are required for A, B, and absent C; got {spk_ids!r}"
        )

    files = {
        "speaker_a_wav": (inputs.speaker_a_wav, False),
        "speaker_b_wav": (inputs.speaker_b_wav, False),
        "enroll_a_wav": (inputs.enroll_a_wav, True),
        "enroll_b_wav": (inputs.enroll_b_wav, True),
        "enroll_c_wav": (inputs.enroll_c_wav, True),
    }
    seen_paths: dict[Path, str] = {}
    seen_hashes: dict[str, str] = {}
    meta: dict[str, dict[str, Any]] = {}

    for role, (path, is_enroll) in files.items():
        if not path.is_file():
            raise FileNotFoundError(f"Missing {role}: {path}")
        resolved = path.resolve()
        if resolved in seen_paths:
            raise SpeakerGuardError(
                f"{role} ({path}) must be a distinct file from {seen_paths[resolved]}"
            )
        seen_paths[resolved] = role

        wav = read_wav_mono16k(path)
        if is_enroll and len(wav) < ORE_SPEAKER_MIN_SAMPLES:
            raise SpeakerGuardError(
                f"{role} ({path}) is too short ({len(wav)} samples < {ORE_SPEAKER_MIN_SAMPLES} min)"
            )
        if len(wav) < 1600:
            raise SpeakerGuardError(f"{role} ({path}) is shorter than 0.1 s ({len(wav)} samples)")
        level = rms(wav)
        if level <= 1e-6:
            raise SpeakerGuardError(f"{role} ({path}) is digital silence (rms={level:.2e})")

        digest = sha256_file(path)
        if digest in seen_hashes:
            raise SpeakerGuardError(
                f"{role} has identical audio SHA-256 ({digest[:12]}) to {seen_hashes[digest]}; "
                "all three speakers and enrollments must be distinct audio files"
            )
        seen_hashes[digest] = role
        meta[role] = {
            "path": str(path),
            "sha256": digest,
            "frames": int(len(wav)),
            "seconds": round(len(wav) / SAMPLE_RATE, 4),
            "rms": round(level, 6),
        }

    validate_slot_disjointness(inputs.slots_a, inputs.slots_b)
    return meta


def auto_select_from_dir(
    auto_dir: Path,
    *,
    lang: str = "en",
    seed: int = DEFAULT_SEED,
    slots_a: dict[str, list[str]] | None = None,
    slots_b: dict[str, list[str]] | None = None,
) -> DemoInputs:
    """Deterministically pick 3 distinct CC-BY / Public Domain speakers from an unpacked dev/demo dir.

    Supports Crowded-Rooms `manifest.json` directories (with top-level `enrollments` and
    `suites`, preferring `H-Quiet-{EN,RU}` / `H-Greek-Quiet`) as well as flat `manifest.json`
    or `manifest.jsonl` speaker directories containing `{speaker, relpath|path, text|reference, license}`.
    """
    man_json = auto_dir / "manifest.json"
    man_jsonl = auto_dir / "manifest.jsonl"
    if not man_json.is_file() and not man_jsonl.is_file():
        raise FileNotFoundError(f"Expected manifest.json or manifest.jsonl inside {auto_dir}")

    enrollments_by_spk: dict[str, Path] = {}
    clips_by_spk: dict[str, list[dict[str, Any]]] = {}

    def _resolve_rel(raw_path: str) -> Path:
        p = Path(raw_path)
        return p if p.is_absolute() else (auto_dir / p)

    if man_json.is_file():
        obj = json.loads(man_json.read_text(encoding="utf-8"))
        for spk, enr in (obj.get("enrollments") or {}).items():
            rel = enr.get("relpath") or enr.get("path")
            if rel:
                p = _resolve_rel(rel)
                if p.is_file():
                    enrollments_by_spk[str(spk)] = p

        candidate_rows: list[dict[str, Any]] = []
        if isinstance(obj.get("suites"), dict):
            preferred = {
                "en": ["H-Quiet-EN"],
                "ru": ["H-Quiet-RU"],
                "el": ["H-Greek-Quiet"],
            }.get(lang.lower(), [])
            ordered_suites = [s for s in preferred if s in obj["suites"]]
            ordered_suites += [
                s for s in sorted(obj["suites"]) if s not in ordered_suites and s.startswith("H-Quiet")
            ]
            for sname in ordered_suites:
                for row in obj["suites"][sname]:
                    candidate_rows.append(row)
        elif isinstance(obj.get("clips"), list):
            candidate_rows.extend(obj["clips"])
    else:
        candidate_rows = [
            json.loads(line)
            for line in man_jsonl.read_text(encoding="utf-8").splitlines()
            if line.strip()
        ]

    for row in candidate_rows:
        row_lang = (row.get("language") or lang).lower()
        if row_lang != lang.lower():
            continue
        lic = row.get("license") or ""
        try:
            validate_open_license(lic)
        except ValueError:
            continue
        spk = str(row.get("speaker") or "").strip()
        rel = row.get("relpath") or row.get("path")
        text = str(row.get("reference") or row.get("text") or "").strip()
        if not spk or not rel:
            continue
        wav_path = _resolve_rel(rel)
        if not wav_path.is_file():
            continue
        enr_rel = row.get("enrollment_relpath") or row.get("enrollment_path")
        if enr_rel and spk not in enrollments_by_spk:
            ep = _resolve_rel(enr_rel)
            if ep.is_file():
                enrollments_by_spk[spk] = ep
        clips_by_spk.setdefault(spk, []).append({
            "id": str(row.get("id") or wav_path.stem),
            "path": wav_path,
            "text": text,
            "license": lic,
            "source": str(row.get("source") or ""),
        })

    # Keep speakers with an enrollment WAV (or >= 2 distinct clips where one serves as enrollment)
    eligible: list[tuple[str, dict[str, Any], Path]] = []
    for spk in sorted(clips_by_spk):
        clips = sorted(clips_by_spk[spk], key=lambda c: c["id"])
        enr_path = enrollments_by_spk.get(spk)
        if enr_path is not None:
            usable = [c for c in clips if c["path"].resolve() != enr_path.resolve()]
            if usable:
                eligible.append((spk, usable[0], enr_path))
        elif len(clips) >= 2:
            eligible.append((spk, clips[0], clips[1]["path"]))

    if len(eligible) < 3:
        raise SpeakerGuardError(
            f"Auto-selection under {auto_dir} found only {len(eligible)} permissive speakers with "
            "disjoint enrollment + test clips (need at least 3)"
        )

    rng = np.random.default_rng(seed)
    order = rng.permutation(len(eligible))
    picked = [eligible[int(order[i])] for i in range(3)]
    (spk_a, clip_a, enr_a), (spk_b, clip_b, enr_b), (spk_c, _clip_c, enr_c) = picked

    if slots_a is None or slots_b is None:
        auto_a, auto_b = extract_distinctive_slots(clip_a["text"], clip_b["text"], count=3)
        slots_a = slots_a or auto_a
        slots_b = slots_b or auto_b

    return DemoInputs(
        speaker_a_id=spk_a,
        speaker_b_id=spk_b,
        speaker_c_id=spk_c,
        speaker_a_name=f"Speaker A ({spk_a})",
        speaker_b_name=f"Speaker B ({spk_b})",
        speaker_c_name=f"Speaker C absent ({spk_c})",
        speaker_a_wav=clip_a["path"],
        speaker_b_wav=clip_b["path"],
        enroll_a_wav=enr_a,
        enroll_b_wav=enr_b,
        enroll_c_wav=enr_c,
        speaker_a_text=clip_a["text"],
        speaker_b_text=clip_b["text"],
        slots_a=slots_a,
        slots_b=slots_b,
        source_note=f"Auto-picked deterministically (seed={seed}, lang={lang}) from {auto_dir.name}",
    )


def build_two_voice_mix(
    wav_a: np.ndarray,
    wav_b: np.ndarray,
    spec: MixSpec,
    *,
    pad_seconds: float = 0.0,
) -> tuple[np.ndarray, dict[str, Any]]:
    """Build one deterministic 16 kHz mono mix with exact speech-track SNR and sample offsets.

    Returns (mixed_float32, mix_metrics) where `mix_metrics` records exact scaled track RMS,
    measured SNR (dB), start offsets in samples, peak level, and total duration.
    """
    a = np.asarray(wav_a, dtype=np.float64)
    b = np.asarray(wav_b, dtype=np.float64)
    rms_a = rms(a)
    rms_b = rms(b)
    if rms_a <= 1e-8 or rms_b <= 1e-8:
        raise ValueError("Both speaker tracks must have non-zero RMS energy")

    # Normalize Speaker A to TARGET_SPEECH_RMS and scale Speaker B so
    # 20*log10(rms(a_scaled) / rms(b_scaled)) == spec.snr_a_vs_b_db.
    ratio_b_to_a = 10.0 ** (-spec.snr_a_vs_b_db / 20.0)
    a_scaled = a * (TARGET_SPEECH_RMS / rms_a)
    b_scaled = b * ((TARGET_SPEECH_RMS * ratio_b_to_a) / rms_b)

    pad_samples = int(round(max(pad_seconds, 0.0) * SAMPLE_RATE))
    start_a = pad_samples + int(round(spec.offset_a_s * SAMPLE_RATE))
    start_b = pad_samples + int(round(spec.offset_b_s * SAMPLE_RATE))
    total_len = max(start_a + len(a_scaled), start_b + len(b_scaled)) + pad_samples

    track_a = np.zeros(total_len, dtype=np.float64)
    track_b = np.zeros(total_len, dtype=np.float64)
    track_a[start_a: start_a + len(a_scaled)] = a_scaled
    track_b[start_b: start_b + len(b_scaled)] = b_scaled
    total = track_a + track_b

    peak = float(np.max(np.abs(total))) if total_len else 0.0
    headroom_scale = 1.0
    if peak > 0.95:
        headroom_scale = 0.95 / peak
        total *= headroom_scale
        a_scaled *= headroom_scale
        b_scaled *= headroom_scale
        peak = float(np.max(np.abs(total)))

    final_rms_a = rms(a_scaled)
    final_rms_b = rms(b_scaled)
    measured_snr_db = 20.0 * math.log10(final_rms_a / final_rms_b)

    metrics = {
        "target_snr_a_vs_b_db": spec.snr_a_vs_b_db,
        "measured_snr_a_vs_b_db": round(measured_snr_db, 4),
        "offset_a_s": spec.offset_a_s,
        "offset_b_s": spec.offset_b_s,
        "start_a_samples": start_a,
        "start_b_samples": start_b,
        "pad_samples": pad_samples,
        "frames": total_len,
        "seconds": round(total_len / SAMPLE_RATE, 4),
        "peak": round(peak, 5),
        "headroom_scale": round(headroom_scale, 6),
    }
    return total.astype(np.float32), metrics


def generate_canonical_mixes(
    inputs: DemoInputs,
    out_dir: Path,
    *,
    pad_seconds: float = 0.0,
) -> tuple[dict[str, dict[str, Any]], list[dict[str, Any]]]:
    """Validate inputs, stage self-contained enrollment WAVs, and write all 6 canonical mixes."""
    input_meta = validate_demo_inputs(inputs)
    audio_dir = out_dir / "audio"
    audio_dir.mkdir(parents=True, exist_ok=True)

    wav_a = read_wav_mono16k(inputs.speaker_a_wav)
    wav_b = read_wav_mono16k(inputs.speaker_b_wav)

    # Copy normalized enrollment WAVs into out_dir/audio so the output bundle is self-contained.
    staged_enroll: dict[str, dict[str, Any]] = {}
    for key, src_path in (
        ("profile_a", inputs.enroll_a_wav),
        ("profile_b", inputs.enroll_b_wav),
        ("profile_c_absent", inputs.enroll_c_wav),
    ):
        enr_wav = read_wav_mono16k(src_path)
        rel = f"audio/enroll_{key}.wav"
        dst = out_dir / rel
        digest, frames = write_wav_mono16k(dst, enr_wav)
        staged_enroll[key] = {
            "relpath": rel,
            "path": str(dst),
            "source_path": str(src_path),
            "sha256": digest,
            "frames": frames,
            "seconds": round(frames / SAMPLE_RATE, 4),
        }

    mixes_out: list[dict[str, Any]] = []
    for spec in CANONICAL_MIXES:
        mixed, metrics = build_two_voice_mix(wav_a, wav_b, spec, pad_seconds=pad_seconds)
        rel = f"audio/mix_{spec.index:02d}_{spec.mix_id}.wav"
        dst = out_dir / rel
        digest, frames = write_wav_mono16k(dst, mixed)
        mixes_out.append({
            "index": spec.index,
            "mix_id": spec.mix_id,
            "label": spec.label,
            "axis": spec.axis,
            "description": spec.description,
            "relpath": rel,
            "path": str(dst),
            "audio_sha256": digest,
            **metrics,
            "frames": frames,
        })

    return {"inputs": input_meta, "enrollments": staged_enroll}, mixes_out


def build_ore_run_command(
    ore_cli: Path,
    model_path: Path,
    clip_wav: Path,
    threads: int,
    *,
    owner_wav: Path | None = None,
    speaker_weights: Path | None = None,
) -> list[str]:
    """Build exact native `ore-cli run` argv matching engine/tools/ore_cli.c."""
    cmd = [
        str(ore_cli.resolve()),
        "run",
        str(model_path.resolve()),
        str(clip_wav.resolve()),
        str(threads),
    ]
    if owner_wav is not None:
        if speaker_weights is None:
            raise ValueError("--owner-wav requires --speaker-weights")
        cmd.extend([
            "--owner-wav",
            str(owner_wav.resolve()),
            "--speaker-weights",
            str(speaker_weights.resolve()),
        ])
    return cmd


def run_ore_cell(
    *,
    ore_cli: Path,
    model_path: Path,
    clip_wav: Path,
    threads: int,
    beam: int = 1,
    owner_wav: Path | None = None,
    speaker_weights: Path | None = None,
) -> dict[str, Any]:
    """Execute one native `ore-cli run` invocation and capture transcript + timings."""
    cmd = build_ore_run_command(
        ore_cli,
        model_path,
        clip_wav,
        threads,
        owner_wav=owner_wav,
        speaker_weights=speaker_weights,
    )
    env = os.environ.copy()
    env["ORE_WHOLE"] = "1"
    env["ORE_BEAM"] = str(beam)

    t0 = time.monotonic()
    proc = subprocess.run(cmd, env=env, capture_output=True, text=True, check=False)
    wall_ms = round((time.monotonic() - t0) * 1000.0, 2)
    if proc.returncode != 0:
        raise RuntimeError(
            f"ore-cli exited with code {proc.returncode} for {clip_wav.name}: {proc.stderr.strip()}"
        )
    text = proc.stdout.strip()
    timings: dict[str, float] = {}
    m = TIMING_RE.search(proc.stderr or "")
    if m:
        timings = {k: float(v) for k, v in m.groupdict().items()}
    return {
        "text": text,
        "wall_ms": wall_ms,
        "timings_ms": timings,
        "command": " ".join(shlex.quote(arg) for arg in cmd),
    }


def match_slots(transcript: str, slots: dict[str, list[str]]) -> dict[str, dict[str, Any]]:
    """Match each slot's whole-word normalized phrase variants against `transcript`."""
    norm_t = norm_text(transcript)
    padded = f" {norm_t} " if norm_t else ""
    results: dict[str, dict[str, Any]] = {}
    for slot_name, variants in slots.items():
        matched_variant: str | None = None
        for v in variants:
            nv = norm_text(v)
            if nv and f" {nv} " in padded:
                matched_variant = v
                break
        results[slot_name] = {
            "expected": variants,
            "matched": matched_variant is not None,
            "matched_variant": matched_variant,
        }
    return results


def score_cell(
    profile_key: str,
    transcript: str,
    slots_a: dict[str, list[str]],
    slots_b: dict[str, list[str]],
) -> dict[str, Any]:
    """Score one (mix, profile) transcript for exact keyword flip fidelity and crosstalk."""
    norm_t = norm_text(transcript)
    word_count = len(norm_t.split()) if norm_t else 0
    matches_a = match_slots(transcript, slots_a)
    matches_b = match_slots(transcript, slots_b)
    hits_a = sum(1 for v in matches_a.values() if v["matched"])
    hits_b = sum(1 for v in matches_b.values() if v["matched"])
    total_a = len(slots_a)
    total_b = len(slots_b)

    if profile_key == "profile_a":
        target_hits, target_total = hits_a, total_a
        crosstalk_hits = hits_b
        passed: bool | None = (hits_a == total_a and hits_b == 0)
    elif profile_key == "profile_b":
        target_hits, target_total = hits_b, total_b
        crosstalk_hits = hits_a
        passed = (hits_b == total_b and hits_a == 0)
    elif profile_key == "profile_c_absent":
        target_hits, target_total = 0, 0
        crosstalk_hits = hits_a + hits_b
        passed = (word_count <= 1 and crosstalk_hits == 0)
    else:  # "off"
        target_hits, target_total = 0, 0
        crosstalk_hits = 0
        passed = None

    return {
        "word_count": word_count,
        "matches_a": matches_a,
        "matches_b": matches_b,
        "hits_a": hits_a,
        "total_a": total_a,
        "hits_b": hits_b,
        "total_b": total_b,
        "target_hits": target_hits,
        "target_total": target_total,
        "crosstalk_hits": crosstalk_hits,
        "passed": passed,
    }


def summarize_results(mix_rows: list[dict[str, Any]]) -> dict[str, Any]:
    """Aggregate exact flip fidelity across all 6 canonical mixes."""
    mixes_passed = 0
    a_hits = a_total = 0
    b_hits = b_total = 0
    crosstalk_leaks = 0
    absent_c_pass = 0
    absent_c_words: list[int] = []

    for row in mix_rows:
        ca = row["profiles"]["profile_a"]["score"]
        cb = row["profiles"]["profile_b"]["score"]
        cc = row["profiles"]["profile_c_absent"]["score"]

        a_hits += ca["target_hits"]
        a_total += ca["target_total"]
        b_hits += cb["target_hits"]
        b_total += cb["target_total"]
        crosstalk_leaks += ca["crosstalk_hits"] + cb["crosstalk_hits"] + cc["crosstalk_hits"]
        absent_c_words.append(cc["word_count"])
        if cc["passed"]:
            absent_c_pass += 1
        row_ok = bool(ca["passed"] and cb["passed"] and cc["passed"])
        row["flip_passed"] = row_ok
        if row_ok:
            mixes_passed += 1

    n = len(mix_rows)
    return {
        "mixes_total": n,
        "mixes_passed": mixes_passed,
        "flip_fidelity_pct": round(100.0 * mixes_passed / max(n, 1), 2),
        "profile_a_slot_hits": a_hits,
        "profile_a_slot_total": a_total,
        "profile_a_recall_pct": round(100.0 * a_hits / max(a_total, 1), 2),
        "profile_b_slot_hits": b_hits,
        "profile_b_slot_total": b_total,
        "profile_b_recall_pct": round(100.0 * b_hits / max(b_total, 1), 2),
        "total_crosstalk_leaks": crosstalk_leaks,
        "absent_c_passed": absent_c_pass,
        "absent_c_total_words": sum(absent_c_words),
        "absent_c_max_words": max(absent_c_words) if absent_c_words else 0,
        "overall_passed": (n > 0 and mixes_passed == n),
    }


def run_demo(
    *,
    inputs: DemoInputs,
    ore_cli: Path,
    model_path: Path,
    speaker_weights: Path,
    out_dir: Path,
    threads: int = 4,
    beam: int = 1,
    pad_seconds: float = 0.0,
    embed_audio: bool = False,
) -> dict[str, Any]:
    """Build all 6 canonical mixes, execute native `ore-cli` across all 24 cells, score, and write artifacts."""
    if not ore_cli.is_file():
        raise FileNotFoundError(f"ore-cli binary not found: {ore_cli}")
    if not model_path.is_file():
        raise FileNotFoundError(f"Model GGUF not found: {model_path}")
    if not speaker_weights.is_file():
        raise FileNotFoundError(f"Speaker weights not found: {speaker_weights}")

    out_dir.mkdir(parents=True, exist_ok=True)
    staged, mixes = generate_canonical_mixes(inputs, out_dir, pad_seconds=pad_seconds)

    mix_rows: list[dict[str, Any]] = []
    for mix in mixes:
        mix_wav = Path(mix["path"])
        profiles_out: dict[str, Any] = {}
        for pkey, plabel in PROFILE_SPECS:
            owner_wav = Path(staged["enrollments"][pkey]["path"]) if pkey != "off" else None
            spk_w = speaker_weights if pkey != "off" else None
            cell = run_ore_cell(
                ore_cli=ore_cli,
                model_path=model_path,
                clip_wav=mix_wav,
                threads=threads,
                beam=beam,
                owner_wav=owner_wav,
                speaker_weights=spk_w,
            )
            score = score_cell(pkey, cell["text"], inputs.slots_a, inputs.slots_b)
            profiles_out[pkey] = {
                "label": plabel,
                **cell,
                "score": score,
            }
        mix_rows.append({
            **mix,
            "profiles": profiles_out,
        })

    summary = summarize_results(mix_rows)
    report: dict[str, Any] = {
        "schema": "openramble.demo_two_voices.v1",
        "provenance": {
            "ore_cli": str(ore_cli),
            "model_path": str(model_path),
            "model_sha256": sha256_file(model_path),
            "speaker_weights": str(speaker_weights),
            "speaker_weights_sha256": sha256_file(speaker_weights),
            "threads": threads,
            "beam": beam,
            "pad_seconds": pad_seconds,
            "source_note": inputs.source_note,
        },
        "speakers": {
            "a": {
                "id": inputs.speaker_a_id,
                "name": inputs.speaker_a_name,
                "reference_text": inputs.speaker_a_text,
                "slots": inputs.slots_a,
                "enrollment": staged["enrollments"]["profile_a"],
            },
            "b": {
                "id": inputs.speaker_b_id,
                "name": inputs.speaker_b_name,
                "reference_text": inputs.speaker_b_text,
                "slots": inputs.slots_b,
                "enrollment": staged["enrollments"]["profile_b"],
            },
            "c_absent": {
                "id": inputs.speaker_c_id,
                "name": inputs.speaker_c_name,
                "enrollment": staged["enrollments"]["profile_c_absent"],
            },
        },
        "inputs": staged["inputs"],
        "summary": summary,
        "mixes": mix_rows,
    }

    (out_dir / "two_voices_report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (out_dir / "two_voices_report.md").write_text(
        render_markdown(report), encoding="utf-8"
    )
    (out_dir / "two_voices_demo.html").write_text(
        render_html(report, out_dir=out_dir, embed_audio=embed_audio), encoding="utf-8"
    )
    return report


def _fmt_slots(slots: dict[str, list[str]]) -> str:
    return ", ".join(f"{k}: `{' / '.join(v)}`" for k, v in slots.items())


def _md_escape(text: str) -> str:
    clean = (text or "").replace("|", "\\|").replace("\n", " ").strip()
    return clean if clean else "(empty)"


def render_markdown(report: dict[str, Any]) -> str:
    """Render a clean plain-writing Markdown report (no em or en dashes)."""
    s = report["summary"]
    prov = report["provenance"]
    sp_a = report["speakers"]["a"]
    sp_b = report["speakers"]["b"]
    sp_c = report["speakers"]["c_absent"]

    verdict = "PASS" if s["overall_passed"] else "FAIL"
    lines = [
        "# Two conflicting appointments: Voice Profile verification report",
        "",
        f"Overall verdict: **{verdict}** (`{s['mixes_passed']}/{s['mixes_total']}` canonical mixes flipped cleanly).",
        "",
        "## Provenance and target slots",
        "",
        f"- Model: `{Path(prov['model_path']).name}` (SHA-256 `{prov['model_sha256'][:12]}...`)",
        f"- Speaker weights: `{Path(prov['speaker_weights']).name}` (SHA-256 `{prov['speaker_weights_sha256'][:12]}...`)",
        f"- Engine settings: `threads={prov['threads']}`, `ORE_BEAM={prov['beam']}`, `ORE_WHOLE=1`",
        f"- {sp_a['name']}: {_fmt_slots(sp_a['slots'])}",
        f"- {sp_b['name']}: {_fmt_slots(sp_b['slots'])}",
        f"- {sp_c['name']}: absent from every mix (target `<= 1` emitted word, zero crosstalk)",
    ]
    if prov.get("source_note"):
        lines.append(f"- Source selection: {prov['source_note']}")

    lines.extend([
        "",
        "## Flip fidelity summary",
        "",
        "| Metric | Result | Target |",
        "|---|---:|---:|",
        f"| Mixes passed (all 3 profiles clean) | `{s['mixes_passed']} / {s['mixes_total']}` ({s['flip_fidelity_pct']:.1f}%) | `6 / 6` |",
        f"| Profile A target slot recall | `{s['profile_a_slot_hits']} / {s['profile_a_slot_total']}` ({s['profile_a_recall_pct']:.1f}%) | `100.0%` |",
        f"| Profile B target slot recall | `{s['profile_b_slot_hits']} / {s['profile_b_slot_total']}` ({s['profile_b_recall_pct']:.1f}%) | `100.0%` |",
        f"| Crosstalk leaks across 18 locked runs | `{s['total_crosstalk_leaks']}` | `0` |",
        f"| Absent Speaker C passes (`<= 1` word) | `{s['absent_c_passed']} / {s['mixes_total']}` (max `{s['absent_c_max_words']}` words) | `6 / 6` (`<= 1`) |",
        "",
        "## Side-by-side results across all 6 canonical mixes",
        "",
        "| # | Mix condition | SNR A/B | Offsets (A / B) | Voice Profile OFF | Profile A | Profile B | Profile C (absent) | Flip |",
        "|---:|---|---:|---:|---|---|---|---|---|",
    ])

    for row in report["mixes"]:
        p = row["profiles"]
        status = "PASS" if row["flip_passed"] else "FAIL"
        c_words = p["profile_c_absent"]["score"]["word_count"]
        c_cell = f"{_md_escape(p['profile_c_absent']['text'])} (`{c_words}w`)"
        lines.append(
            f"| {row['index']} | {row['label']} | {row['measured_snr_a_vs_b_db']:+.2f} dB "
            f"| {row['offset_a_s']:.1f}s / {row['offset_b_s']:.1f}s "
            f"| {_md_escape(p['off']['text'])} "
            f"| {_md_escape(p['profile_a']['text'])} "
            f"| {_md_escape(p['profile_b']['text'])} "
            f"| {c_cell} "
            f"| **{status}** |"
        )

    lines.extend([
        "",
        "## Per-mix audio digests",
        "",
        "| Mix file | Duration | SHA-256 |",
        "|---|---:|---|",
    ])
    for row in report["mixes"]:
        lines.append(f"| `{row['relpath']}` | {row['seconds']:.2f} s | `{row['audio_sha256']}` |")

    lines.append("")
    return "\n".join(lines)


def _audio_src(relpath: str, out_dir: Path, embed_audio: bool) -> str:
    if not embed_audio:
        return relpath
    raw = (out_dir / relpath).read_bytes()
    b64 = base64.b64encode(raw).decode("ascii")
    return f"data:audio/wav;base64,{b64}"


def _highlight_transcript(
    text: str,
    own_slots: dict[str, dict[str, Any]],
    other_slots: dict[str, dict[str, Any]],
) -> str:
    """Safely render transcript HTML with subtle spans around matched target and crosstalk phrases."""
    if not text.strip():
        return '<span class="empty-out">(silence)</span>'
    escaped = html.escape(text)
    replacements: list[tuple[str, str]] = []
    for info in own_slots.values():
        v = info.get("matched_variant")
        if v:
            replacements.append((v, "hit-own"))
    for info in other_slots.values():
        v = info.get("matched_variant")
        if v:
            replacements.append((v, "hit-leak"))
    # Highlight longer phrases first without touching HTML tags.
    replacements.sort(key=lambda pair: len(pair[0]), reverse=True)
    for phrase, cls in replacements:
        tokens = phrase.split()
        if not tokens:
            continue
        inner = r"[\s:.\-]+".join(re.escape(html.escape(tok)) for tok in tokens)
        pat = re.compile(r"(?i)(?<![\w<>])(" + inner + r")(?![\w<>])")
        escaped = pat.sub(rf'<mark class="{cls}">\1</mark>', escaped, count=1)
    return escaped


def render_html(report: dict[str, Any], *, out_dir: Path, embed_audio: bool = False) -> str:
    """Render a minimal, self-contained offline HTML interactive comparison page."""
    s = report["summary"]
    prov = report["provenance"]
    sp_a = report["speakers"]["a"]
    sp_b = report["speakers"]["b"]
    sp_c = report["speakers"]["c_absent"]

    def _slot_pills(slots: dict[str, list[str]]) -> str:
        return "".join(
            f'<span class="slot-pill"><b>{html.escape(k)}</b> {html.escape(v[0])}</span>'
            for k, v in slots.items()
        )

    enroll_cards = []
    for spk, role_cls, role_desc, slots in (
        (sp_a, "role-a", "Active speaker in all 6 mixes", sp_a["slots"]),
        (sp_b, "role-b", "Active speaker in all 6 mixes", sp_b["slots"]),
        (sp_c, "role-c", "Absent from every mix (control)", None),
    ):
        src = _audio_src(spk["enrollment"]["relpath"], out_dir, embed_audio)
        pills = f'<div class="slot-row">{_slot_pills(slots)}</div>' if slots else ""
        enroll_cards.append(
            f'<div class="enroll-card {role_cls}">'
            f'<div class="enroll-head"><h3>{html.escape(spk["name"])}</h3>'
            f'<span class="enroll-sub">{html.escape(role_desc)}</span></div>'
            f'{pills}'
            f'<audio controls preload="metadata" src="{src}"></audio>'
            f'</div>'
        )

    mix_tabs = []
    mix_cards = []
    for row in report["mixes"]:
        src = _audio_src(row["relpath"], out_dir, embed_audio)
        passed = row["flip_passed"]
        badge_cls = "badge-pass" if passed else "badge-fail"
        badge_txt = "Flip verified" if passed else "Mismatch"
        p = row["profiles"]

        mix_tabs.append(
            f'<button class="tab-btn" type="button" data-target="mix-{row["index"]}">'
            f'<span class="tab-num">0{row["index"]}</span> {html.escape(row["label"])}'
            f'</button>'
        )

        profile_blocks = []
        for pkey, _ in PROFILE_SPECS:
            cell = p[pkey]
            sc = cell["score"]
            if pkey == "profile_a":
                rendered = _highlight_transcript(cell["text"], sc["matches_a"], sc["matches_b"])
                meta_txt = f'{sc["target_hits"]}/{sc["target_total"]} slots, {sc["crosstalk_hits"]} leaks'
                card_cls = "p-card p-a" + (" is-pass" if sc["passed"] else " is-fail")
            elif pkey == "profile_b":
                rendered = _highlight_transcript(cell["text"], sc["matches_b"], sc["matches_a"])
                meta_txt = f'{sc["target_hits"]}/{sc["target_total"]} slots, {sc["crosstalk_hits"]} leaks'
                card_cls = "p-card p-b" + (" is-pass" if sc["passed"] else " is-fail")
            elif pkey == "profile_c_absent":
                all_other = {**sc["matches_a"], **sc["matches_b"]}
                rendered = _highlight_transcript(cell["text"], {}, all_other)
                meta_txt = f'{sc["word_count"]} word(s), target <= 1'
                card_cls = "p-card p-c" + (" is-pass" if sc["passed"] else " is-fail")
            else:
                rendered = _highlight_transcript(cell["text"], {}, {})
                meta_txt = f'{sc["word_count"]} words (unconditioned)'
                card_cls = "p-card p-off"

            profile_blocks.append(
                f'<div class="{card_cls}">'
                f'<div class="p-head"><span class="p-name">{html.escape(cell["label"])}</span>'
                f'<span class="p-meta">{html.escape(meta_txt)}</span></div>'
                f'<p class="p-text">{rendered}</p>'
                f'<div class="p-foot">{cell["wall_ms"]:.0f} ms</div>'
                f'</div>'
            )

        mix_cards.append(
            f'<section class="mix-card" id="mix-{row["index"]}" data-axis="{html.escape(row["axis"])}">'
            f'<div class="mix-top">'
            f'<div><div class="mix-kicker">Mix 0{row["index"]} | SNR A/B {row["measured_snr_a_vs_b_db"]:+.1f} dB | '
            f'Start A {row["offset_a_s"]:.1f}s / B {row["offset_b_s"]:.1f}s | {row["seconds"]:.2f}s</div>'
            f'<h2>{html.escape(row["label"])}</h2>'
            f'<p class="mix-desc">{html.escape(row["description"])}</p></div>'
            f'<span class="badge {badge_cls}">{badge_txt}</span>'
            f'</div>'
            f'<div class="player-bar">'
            f'<span class="player-label">Same mixed audio file</span>'
            f'<audio controls preload="metadata" src="{src}"></audio>'
            f'<code class="sha">sha256 {row["audio_sha256"][:12]}</code>'
            f'</div>'
            f'<div class="profile-grid">{"".join(profile_blocks)}</div>'
            f'</section>'
        )

    verdict_cls = "badge-pass" if s["overall_passed"] else "badge-fail"
    verdict_word = "ALL 6 MIXES VERIFIED" if s["overall_passed"] else f"{s['mixes_passed']}/{s['mixes_total']} MIXES PASSED"

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="icon" href="data:,">
<title>OpenRamble Two-Voices Demo: Same Audio, Four Voice Profiles</title>
<style>
  :root {{
    --bg: #f8f7f4;
    --surface: #ffffff;
    --ink: #171717;
    --muted: #64645f;
    --line: #e6e4dd;
    --accent-a: #1d5b4c;
    --accent-a-bg: #ebf6f2;
    --accent-b: #284b8c;
    --accent-b-bg: #edf3fc;
    --accent-c: #6b5328;
    --accent-c-bg: #faf4e6;
    --pass: #1b6e44;
    --pass-bg: #e7f6ee;
    --fail: #a62b2b;
    --fail-bg: #fdecec;
    --radius: 14px;
  }}
  * {{ box-sizing: border-box; }}
  body {{
    margin: 0;
    background: var(--bg);
    color: var(--ink);
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
    line-height: 1.5;
    -webkit-font-smoothing: antialiased;
  }}
  .wrap {{ max-width: 1120px; margin: 0 auto; padding: 40px 24px 72px; }}
  header {{ margin-bottom: 32px; }}
  .eyebrow {{
    display: inline-flex; align-items: center; gap: 10px;
    font-size: 12px; font-weight: 600; letter-spacing: 0.06em; text-transform: uppercase;
    color: var(--muted); margin-bottom: 10px;
  }}
  h1 {{ font-size: clamp(28px, 4vw, 40px); line-height: 1.12; letter-spacing: -0.025em; margin: 0 0 12px; }}
  .lead {{ font-size: 17px; color: var(--muted); max-width: 720px; margin: 0 0 24px; }}
  .stats {{
    display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 12px;
    margin-bottom: 28px;
  }}
  .stat {{
    background: var(--surface); border: 1px solid var(--line); border-radius: var(--radius);
    padding: 16px 18px;
  }}
  .stat-val {{ font-size: 26px; font-weight: 700; letter-spacing: -0.02em; font-variant-numeric: tabular-nums; }}
  .stat-lbl {{ font-size: 13px; color: var(--muted); margin-top: 2px; }}
  .enroll-grid {{
    display: grid; grid-template-columns: repeat(auto-fit, minmax(290px, 1fr)); gap: 14px;
    margin-bottom: 32px;
  }}
  .enroll-card {{
    background: var(--surface); border: 1px solid var(--line); border-radius: var(--radius);
    padding: 16px 18px; display: flex; flex-direction: column; justify-content: space-between;
  }}
  .enroll-head {{ display: flex; justify-content: space-between; align-items: baseline; gap: 8px; margin-bottom: 8px; }}
  .enroll-head h3 {{ margin: 0; font-size: 15px; }}
  .enroll-sub {{ font-size: 12px; color: var(--muted); }}
  .slot-row {{ display: flex; flex-wrap: wrap; gap: 6px; margin-bottom: 10px; }}
  .slot-pill {{
    font-size: 12px; padding: 3px 9px; border-radius: 999px;
    background: var(--bg); border: 1px solid var(--line);
  }}
  .slot-pill b {{ color: var(--muted); font-weight: 600; margin-right: 4px; }}
  audio {{ width: 100%; height: 36px; }}
  .tabs {{
    display: flex; flex-wrap: wrap; gap: 8px; margin-bottom: 20px;
    position: sticky; top: 0; z-index: 10; background: rgba(248, 247, 244, 0.92);
    backdrop-filter: blur(8px); padding: 10px 0;
  }}
  .tab-btn {{
    appearance: none; border: 1px solid var(--line); background: var(--surface);
    color: var(--ink); font-size: 13px; padding: 7px 12px; border-radius: 999px;
    cursor: pointer; transition: background 120ms ease, border-color 120ms ease;
  }}
  .tab-btn:hover, .tab-btn.active {{ background: var(--ink); color: #fff; border-color: var(--ink); }}
  .tab-num {{ font-family: ui-monospace, SFMono-Regular, Menlo, monospace; opacity: 0.7; margin-right: 4px; }}
  .mix-card {{
    background: var(--surface); border: 1px solid var(--line); border-radius: 18px;
    padding: 22px 24px; margin-bottom: 20px;
  }}
  .mix-top {{ display: flex; justify-content: space-between; align-items: flex-start; gap: 16px; margin-bottom: 14px; }}
  .mix-kicker {{ font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; color: var(--muted); margin-bottom: 4px; }}
  .mix-card h2 {{ margin: 0 0 4px; font-size: 20px; letter-spacing: -0.015em; }}
  .mix-desc {{ margin: 0; font-size: 14px; color: var(--muted); }}
  .badge {{
    display: inline-block; font-size: 12px; font-weight: 600; padding: 5px 11px;
    border-radius: 999px; white-space: nowrap;
  }}
  .badge-pass {{ background: var(--pass-bg); color: var(--pass); }}
  .badge-fail {{ background: var(--fail-bg); color: var(--fail); }}
  .player-bar {{
    display: grid; grid-template-columns: auto 1fr auto; align-items: center; gap: 14px;
    background: var(--bg); border: 1px solid var(--line); border-radius: 12px;
    padding: 10px 14px; margin-bottom: 16px;
  }}
  .player-label {{ font-size: 12px; font-weight: 600; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; }}
  .sha {{ font-size: 12px; color: var(--muted); }}
  .profile-grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(230px, 1fr)); gap: 12px; }}
  .p-card {{
    border: 1px solid var(--line); border-radius: 12px; padding: 14px 16px;
    display: flex; flex-direction: column; justify-content: space-between; background: #fff;
  }}
  .p-a {{ border-top: 3px solid var(--accent-a); }}
  .p-b {{ border-top: 3px solid var(--accent-b); }}
  .p-c {{ border-top: 3px solid var(--accent-c); }}
  .p-off {{ border-top: 3px solid #bdbab0; background: #fcfbf9; }}
  .p-card.is-fail {{ border-color: #e6a8a8; }}
  .p-head {{ display: flex; justify-content: space-between; align-items: baseline; gap: 8px; margin-bottom: 8px; }}
  .p-name {{ font-size: 13px; font-weight: 700; }}
  .p-meta {{ font-size: 11px; color: var(--muted); font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }}
  .p-text {{ margin: 0 0 10px; font-size: 15px; line-height: 1.45; min-height: 44px; }}
  .p-foot {{ font-size: 11px; color: var(--muted); font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }}
  .empty-out {{ color: var(--muted); font-style: italic; }}
  mark.hit-own {{ background: var(--pass-bg); color: var(--pass); padding: 1px 4px; border-radius: 4px; font-weight: 600; }}
  mark.hit-leak {{ background: var(--fail-bg); color: var(--fail); padding: 1px 4px; border-radius: 4px; font-weight: 600; }}
  footer {{ margin-top: 28px; font-size: 12px; color: var(--muted); font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }}
  @media (max-width: 720px) {{
    .player-bar {{ grid-template-columns: 1fr; }}
  }}
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="eyebrow">
      <span>OpenRamble Voice Profile Demo</span>
      <span class="badge {verdict_cls}">{verdict_word}</span>
    </div>
    <h1>Same audio. Four voice profiles.</h1>
    <p class="lead">
      Two speakers say conflicting details at the same time across 6 loudness and start-order mixes.
      Every card below runs native <code>ore-cli</code> offline on the exact same WAV file with Voice Profile OFF,
      Profile A, Profile B, and absent Profile C.
    </p>
    <div class="stats">
      <div class="stat"><div class="stat-val">{s['mixes_passed']}/{s['mixes_total']}</div><div class="stat-lbl">Mixes flipped cleanly</div></div>
      <div class="stat"><div class="stat-val">{s['profile_a_recall_pct']:.0f}% / {s['profile_b_recall_pct']:.0f}%</div><div class="stat-lbl">Profile A / B slot recall</div></div>
      <div class="stat"><div class="stat-val">{s['total_crosstalk_leaks']}</div><div class="stat-lbl">Crosstalk slot leaks</div></div>
      <div class="stat"><div class="stat-val">{s['absent_c_max_words']}w</div><div class="stat-lbl">Absent speaker max words</div></div>
    </div>
    <div class="enroll-grid">{"".join(enroll_cards)}</div>
  </header>

  <nav class="tabs" aria-label="Jump to mix">
    <button class="tab-btn active" type="button" data-target="all">All 6 mixes</button>
    {"".join(mix_tabs)}
  </nav>

  <main>{"".join(mix_cards)}</main>

  <footer>
    Model: {html.escape(Path(prov['model_path']).name)} ({prov['model_sha256'][:12]}) |
    Speaker weights: {html.escape(Path(prov['speaker_weights']).name)} ({prov['speaker_weights_sha256'][:12]}) |
    threads={prov['threads']} | ORE_BEAM={prov['beam']} | offline native ore-cli
  </footer>
</div>
<script>
  const buttons = document.querySelectorAll('.tab-btn');
  const cards = document.querySelectorAll('.mix-card');
  buttons.forEach((btn) => {{
    btn.addEventListener('click', () => {{
      buttons.forEach((b) => b.classList.remove('active'));
      btn.classList.add('active');
      const target = btn.getAttribute('data-target');
      cards.forEach((card) => {{
        card.style.display = (target === 'all' || card.id === target) ? '' : 'none';
      }});
    }});
  }});
</script>
</body>
</html>
"""


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(
        description="Build 6 canonical two-speaker mixes and run native ore-cli across 4 Voice Profiles."
    )
    ap.add_argument("--ore-cli", type=Path, required=True, help="Path to native ore-cli binary")
    ap.add_argument("--model", type=Path, required=True, help="Path to TS-FastConformer GGUF model")
    ap.add_argument("--speaker-weights", type=Path, required=True, help="Path to speaker weight.bin")
    ap.add_argument("--out", type=Path, required=True, help="Output directory for WAVs, JSON, Markdown, and HTML")
    ap.add_argument("--threads", type=int, default=4, help="CPU threads passed to ore-cli (default: 4)")
    ap.add_argument("--beam", type=int, default=1, help="ORE_BEAM width (default: 1)")
    ap.add_argument("--pad-seconds", type=float, default=0.0, help="Optional leading/trailing silence padding in seconds")
    ap.add_argument("--embed-audio", action="store_true", help="Embed base64 WAV data URIs inside two_voices_demo.html")

    # Mode 1: explicit recordings
    ap.add_argument("--speaker-a-wav", type=Path, help="Clean 16 kHz mono WAV of Speaker A")
    ap.add_argument("--speaker-b-wav", type=Path, help="Clean 16 kHz mono WAV of Speaker B")
    ap.add_argument("--enroll-a-wav", type=Path, help="Clean enrollment WAV for Speaker A (distinct from test clip)")
    ap.add_argument("--enroll-b-wav", type=Path, help="Clean enrollment WAV for Speaker B (distinct from test clip)")
    ap.add_argument("--enroll-c-wav", type=Path, help="Clean enrollment WAV for absent Speaker C")
    ap.add_argument("--speaker-a-id", default="speaker_a", help="Distinct speaker ID for Speaker A")
    ap.add_argument("--speaker-b-id", default="speaker_b", help="Distinct speaker ID for Speaker B")
    ap.add_argument("--speaker-c-id", default="speaker_c", help="Distinct speaker ID for absent Speaker C")
    ap.add_argument("--speaker-a-name", default="Speaker A", help="Display label for Speaker A")
    ap.add_argument("--speaker-b-name", default="Speaker B", help="Display label for Speaker B")
    ap.add_argument("--speaker-c-name", default="Speaker C (absent)", help="Display label for absent Speaker C")
    ap.add_argument("--speaker-a-text", default="", help="Optional reference transcript for Speaker A")
    ap.add_argument("--speaker-b-text", default="", help="Optional reference transcript for Speaker B")
    ap.add_argument(
        "--slots-a",
        default="",
        help="Speaker A conflict slots, e.g. 'Name=Elena,Day=Tuesday,Time=three thirty|3 30'",
    )
    ap.add_argument(
        "--slots-b",
        default="",
        help="Speaker B conflict slots, e.g. 'Name=Marcus,Day=Thursday,Time=eleven fifteen|11 15'",
    )

    # Mode 2: deterministic auto-pick from unpacked CC-BY / Public Domain directory
    ap.add_argument("--auto-dir", type=Path, help="Unpacked dev/demo directory with manifest.json for auto-pick")
    ap.add_argument("--lang", default="en", help="Language for --auto-dir speaker selection (default: en)")
    ap.add_argument("--seed", type=int, default=DEFAULT_SEED, help="Deterministic seed for --auto-dir")
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    parsed_a = parse_slot_spec(args.slots_a) if args.slots_a else None
    parsed_b = parse_slot_spec(args.slots_b) if args.slots_b else None

    if args.auto_dir is not None:
        inputs = auto_select_from_dir(
            args.auto_dir,
            lang=args.lang,
            seed=args.seed,
            slots_a=parsed_a,
            slots_b=parsed_b,
        )
    else:
        required = (
            args.speaker_a_wav,
            args.speaker_b_wav,
            args.enroll_a_wav,
            args.enroll_b_wav,
            args.enroll_c_wav,
        )
        if any(p is None for p in required):
            raise SystemExit(
                "Provide either --auto-dir DIR or all five WAV flags: "
                "--speaker-a-wav, --speaker-b-wav, --enroll-a-wav, --enroll-b-wav, --enroll-c-wav"
            )
        if parsed_a is None or parsed_b is None:
            if args.speaker_a_text and args.speaker_b_text:
                auto_a, auto_b = extract_distinctive_slots(args.speaker_a_text, args.speaker_b_text, count=3)
                parsed_a = parsed_a or auto_a
                parsed_b = parsed_b or auto_b
            else:
                raise SystemExit(
                    "Provide --slots-a and --slots-b (or --speaker-a-text and --speaker-b-text)"
                )
        inputs = DemoInputs(
            speaker_a_id=args.speaker_a_id,
            speaker_b_id=args.speaker_b_id,
            speaker_c_id=args.speaker_c_id,
            speaker_a_name=args.speaker_a_name,
            speaker_b_name=args.speaker_b_name,
            speaker_c_name=args.speaker_c_name,
            speaker_a_wav=args.speaker_a_wav,
            speaker_b_wav=args.speaker_b_wav,
            enroll_a_wav=args.enroll_a_wav,
            enroll_b_wav=args.enroll_b_wav,
            enroll_c_wav=args.enroll_c_wav,
            speaker_a_text=args.speaker_a_text,
            speaker_b_text=args.speaker_b_text,
            slots_a=parsed_a,
            slots_b=parsed_b,
        )

    report = run_demo(
        inputs=inputs,
        ore_cli=args.ore_cli,
        model_path=args.model,
        speaker_weights=args.speaker_weights,
        out_dir=args.out,
        threads=args.threads,
        beam=args.beam,
        pad_seconds=args.pad_seconds,
        embed_audio=args.embed_audio,
    )
    s = report["summary"]
    print(
        f"Two-voices demo finished: {s['mixes_passed']}/{s['mixes_total']} mixes passed "
        f"(A recall {s['profile_a_recall_pct']:.1f}%, B recall {s['profile_b_recall_pct']:.1f}%, "
        f"crosstalk={s['total_crosstalk_leaks']}, absent C max={s['absent_c_max_words']}w). "
        f"Report: {args.out / 'two_voices_demo.html'}"
    )
    return 0 if s["overall_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
