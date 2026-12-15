#!/usr/bin/env python3
"""Deterministic, license-checked, zero-leakage builder for the Crowded-Rooms Benchmark.

Generates both `dev` (for training/checkpoint selection) and `sealed` (final open
evaluation, >= 500 clips per headline row) from permissive public corpora while
enforcing:
  1. Open-license firewall (CC-BY-4.0 / CC-BY-3.0 / CC0-1.0 / Apache-2.0 / MIT).
  2. Zero speaker, normalized-sentence, recording, or RIR-room overlap across
     training/legacy exclusions, `dev`, and `sealed`.
  3. Zero speaker overlap between owners and bystanders inside every split.
  4. Zero utterance overlap between Voice Profile enrollment audio and test clips.
  5. Deterministic WAV synthesis, manifest digests, blind public manifest export,
     and full SHA256SUMS.txt verification.

Usage:
    python3 build_benchmark.py --config sources.json --split sealed --out /mnt/data/crowded-rooms/sealed
    python3 build_benchmark.py --verify /mnt/data/crowded-rooms/sealed
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import struct
import sys
import unicodedata
import wave
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable

import numpy as np

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from spec import (  # noqa: E402
    ALLOWED_OPEN_LICENSES,
    DEV_SEED,
    SAMPLE_RATE,
    SCHEMA_VERSION,
    SEALED_SEED,
    SUITE_BY_NAME,
    SUITES,
    validate_open_license,
)

WORD_RE = re.compile(r"[^\W_]+")


class DisjointnessError(ValueError):
    """Raised when speakers, sentences, recordings, or RIR rooms leak across splits."""


class LicenseError(ValueError):
    """Raised when a non-permissive corpus attempts to enter an open benchmark suite."""


def norm_text(text: str) -> str:
    """Frozen OpenRamble scorecard normalization: NFC, lowercase, ё→е, alphanumeric words."""
    return " ".join(WORD_RE.findall(unicodedata.normalize("NFC", text or "").lower().replace("ё", "е")))


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def read_wav_mono16k(path: Path) -> np.ndarray:
    """Read a 16 kHz mono WAV file as float32 in [-1, 1]. Uses stdlib wave with soundfile fallback."""
    try:
        with wave.open(str(path), "rb") as w:
            ch = w.getnchannels()
            sw = w.getsampwidth()
            sr = w.getframerate()
            n = w.getnframes()
            raw = w.readframes(n)
        if sr != SAMPLE_RATE:
            raise ValueError(f"{path}: expected {SAMPLE_RATE} Hz, got {sr} Hz")
        if sw == 2:
            data = np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0
        elif sw == 4:
            data = np.frombuffer(raw, dtype="<i4").astype(np.float32) / 2147483648.0
        else:
            raise ValueError(f"{path}: unsupported sample width {sw}")
        if ch > 1:
            data = data.reshape(-1, ch).mean(axis=1)
        return np.ascontiguousarray(data, dtype=np.float32)
    except wave.Error:
        import soundfile as sf  # optional fallback for float32/FLAC sources

        data, sr = sf.read(str(path), dtype="float32", always_2d=False)
        if sr != SAMPLE_RATE:
            raise ValueError(f"{path}: expected {SAMPLE_RATE} Hz, got {sr} Hz")
        if data.ndim > 1:
            data = data.mean(axis=1)
        return np.ascontiguousarray(data, dtype=np.float32)


def write_wav_mono16k(path: Path, samples: np.ndarray) -> tuple[str, int]:
    """Write float32 [-1, 1] samples as deterministic 16 kHz mono PCM-16 WAV; return (sha256, n_frames)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    clipped = np.clip(np.asarray(samples, dtype=np.float64), -1.0, 1.0)
    pcm16 = np.round(clipped * 32767.0).astype("<i2")
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        w.writeframes(pcm16.tobytes())
    return sha256_file(path), int(len(pcm16))


def rms(x: np.ndarray) -> float:
    if len(x) == 0:
        return 0.0
    return float(np.sqrt(np.mean(np.square(x, dtype=np.float64))))


def scale_to_snr(signal: np.ndarray, noise: np.ndarray, snr_db: float) -> np.ndarray:
    """Scale `noise` so that 20*log10(rms(signal)/rms(scaled_noise)) == snr_db."""
    r_sig = rms(signal)
    r_noi = rms(noise)
    if r_sig <= 1e-8 or r_noi <= 1e-8:
        return np.zeros_like(noise, dtype=np.float32)
    gain = (r_sig / r_noi) / (10.0 ** (snr_db / 20.0))
    return (noise * gain).astype(np.float32)


def peak_normalize_mix(signal: np.ndarray, background: np.ndarray) -> np.ndarray:
    total = signal.astype(np.float64) + background.astype(np.float64)
    peak = float(np.max(np.abs(total))) if len(total) else 0.0
    if peak > 0.95:
        total *= 0.95 / peak
    return total.astype(np.float32)


def loop_crop(clip: np.ndarray, n_samples: int, rng: np.random.Generator) -> np.ndarray:
    """Deterministically roll and tile `clip` to exact length `n_samples`."""
    if len(clip) == 0:
        return np.zeros(n_samples, dtype=np.float32)
    start = int(rng.integers(0, len(clip)))
    rolled = np.roll(clip, -start)
    if len(rolled) >= n_samples:
        return rolled[:n_samples].astype(np.float32)
    reps = (n_samples + len(rolled) - 1) // len(rolled)
    return np.tile(rolled, reps)[:n_samples].astype(np.float32)


def apply_rir(audio: np.ndarray, rir: np.ndarray | None, rng: np.random.Generator, *,
              allow_synthetic_rir: bool = False) -> np.ndarray:
    """Convolve `audio` with a held-out real RIR (or deterministic synthetic RIR in unit tests)."""
    if rir is not None and len(rir) > 0:
        kernel = rir.astype(np.float64)
        norm = float(np.sqrt(np.sum(kernel * kernel)))
        if norm > 1e-8:
            kernel = kernel / norm
        out = np.convolve(audio.astype(np.float64), kernel, mode="full")[: len(audio)]
        return out.astype(np.float32)
    if not allow_synthetic_rir:
        raise ValueError("Missing real RIR; pass held-out RIRS_NOISES pool or --allow-synthetic-rir for tests")
    length = int(rng.uniform(0.35, 0.75) * SAMPLE_RATE)
    env = 10.0 ** (-3.0 * np.arange(length, dtype=np.float64) / max(length, 1))
    kernel = rng.standard_normal(length) * env * 0.25
    kernel[0] = 0.35
    out = np.convolve(audio.astype(np.float64), kernel, mode="full")[: len(audio)]
    return out.astype(np.float32)


@dataclass
class ExclusionSet:
    """All speakers, normalized sentences, clip/recording IDs, and RIR rooms banned from evaluation."""
    speakers: set[str] = field(default_factory=set)
    sentences: set[str] = field(default_factory=set)
    recordings: set[str] = field(default_factory=set)
    clip_ids: set[str] = field(default_factory=set)
    audio_hashes: set[str] = field(default_factory=set)
    rir_rooms: set[str] = field(default_factory=set)

    def add_record(self, row: dict) -> None:
        if row.get("speaker"):
            self.speakers.add(str(row["speaker"]))
        if row.get("owner_speaker"):
            self.speakers.add(str(row["owner_speaker"]))
        for b in row.get("bystander_speakers", []) or []:
            if b:
                self.speakers.add(str(b))
        for field_name in ("text", "reference", "sentence"):
            val = row.get(field_name)
            if isinstance(val, str) and val.strip():
                nt = norm_text(val)
                if nt:
                    self.sentences.add(nt)
        for bg in row.get("background", []) or []:
            if isinstance(bg, dict) and bg.get("text"):
                nt = norm_text(bg["text"])
                if nt:
                    self.sentences.add(nt)
        if row.get("recording"):
            self.recordings.add(str(row["recording"]))
        if row.get("id"):
            self.clip_ids.add(str(row["id"]))
        if row.get("source_id"):
            self.clip_ids.add(str(row["source_id"]))
        if row.get("audio_sha256"):
            self.audio_hashes.add(str(row["audio_sha256"]))
        if row.get("rir_room"):
            self.rir_rooms.add(str(row["rir_room"]))

    @classmethod
    def from_paths(cls, paths: Iterable[Path]) -> "ExclusionSet":
        ex = cls()
        for path in paths:
            p = Path(path)
            if not p.exists():
                raise FileNotFoundError(f"Exclusion manifest not found: {p}")
            text = p.read_text(encoding="utf-8")
            if p.suffix == ".jsonl":
                for line in text.splitlines():
                    if line.strip():
                        ex.add_record(json.loads(line))
            else:
                obj = json.loads(text)
                if isinstance(obj, list):
                    for row in obj:
                        if isinstance(row, dict):
                            ex.add_record(row)
                elif isinstance(obj, dict):
                    # Handle manifest.json (`suites` dict), inputs.json (suite -> list), or `clips` list.
                    if "suites" in obj and isinstance(obj["suites"], dict):
                        for rows in obj["suites"].values():
                            for row in rows:
                                ex.add_record(row)
                    elif "clips" in obj and isinstance(obj["clips"], list):
                        for row in obj["clips"]:
                            if isinstance(row, dict):
                                ex.add_record(row)
                    else:
                        for val in obj.values():
                            if isinstance(val, list):
                                for row in val:
                                    if isinstance(row, dict):
                                        ex.add_record(row)
        return ex


DISALLOWED_MUSAN_MARKERS = (
    "by-sa",
    "sharealike",
    "share-alike",
    "by-nc",
    "noncommercial",
    "non-commercial",
    "by-nd",
    "noderivs",
    "no-derivs",
)


def is_musan_music_path(path: Path, source: str = "") -> bool:
    """Return True when a clip belongs to MUSAN music/ (subject to per-dir LICENSE filtering)."""
    if source.lower() in ("musan_music", "musan-music"):
        return True
    parts = [p.lower() for p in path.parts]
    return "musan" in parts and "music" in parts


def is_musan_track_permissive(audio_path: Path) -> bool:
    """Inspect the subdirectory LICENSE file for a MUSAN music track; skip CC-BY-SA / NC / ND.

    MUSAN `music/jamendo/` and `music/fma/` ship per-directory `LICENSE` files listing
    per-track licenses (some `CC-BY-SA`). Tracks in `musan/noise` and `musan/speech`
    do not contain Share-Alike items and are untouched.
    """
    lic_path: Path | None = None
    cur = audio_path.parent
    for _ in range(3):
        candidate = cur / "LICENSE"
        if candidate.is_file():
            lic_path = candidate
            break
        if cur.name.lower() == "music" or cur.parent == cur:
            break
        cur = cur.parent
    if lic_path is None:
        return True

    text = lic_path.read_text(encoding="utf-8", errors="replace")
    stem = audio_path.stem.lower()
    name = audio_path.name.lower()
    matched_lines = [ln.lower() for ln in text.splitlines() if stem in ln.lower() or name in ln.lower()]
    scope = "\n".join(matched_lines) if matched_lines else text.lower()
    return not any(marker in scope for marker in DISALLOWED_MUSAN_MARKERS)


def load_jsonl_pool(path: Path, *, allow_local_nc: bool = False) -> list[dict]:
    """Load a source JSONL inventory, validating open licenses and filtering MUSAN music SA/NC."""
    rows: list[dict] = []
    for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        row = json.loads(line)
        if "id" not in row or "path" not in row:
            raise ValueError(f"{path}:{lineno}: missing required 'id' or 'path'")
        audio_path = Path(row["path"])
        # OpenSLR 28 real_rirs_isotropic_noises mixes unverified third-party RIR licenses.
        if "real_rirs_isotropic_noises" in str(audio_path).lower():
            raise LicenseError(
                f"{path}:{lineno} ({row['id']}): OpenSLR 28 real_rirs_isotropic_noises is disallowed; "
                "use BUT ReverbDB (CC-BY-4.0) or OpenSLR 28 simulated_rirs (Apache-2.0)."
            )
        try:
            validate_open_license(row.get("license", ""), allow_local_nc=allow_local_nc)
        except ValueError as exc:
            raise LicenseError(f"{path}:{lineno} ({row['id']}): {exc}") from exc
        if is_musan_music_path(audio_path, str(row.get("source", ""))):
            if not is_musan_track_permissive(audio_path):
                continue
        rows.append(row)
    rows.sort(key=lambda r: (str(r.get("source", "")), str(r["id"])))
    return rows


def verify_disjointness(
    *,
    exclusions: ExclusionSet,
    owner_clips: list[dict],
    bystander_clips: list[dict],
    enrollment_clips: list[dict],
    noise_clips: list[dict],
    rir_clips: list[dict],
    other_split: ExclusionSet | None = None,
) -> dict:
    """Hard-assert zero leakage across exclusions, other splits, owners/bystanders, and enrollments."""
    errors: list[str] = []

    def check_against(pool_name: str, rows: list[dict], banned: ExclusionSet, label: str) -> None:
        for r in rows:
            cid = str(r.get("id", ""))
            spk = str(r.get("speaker", "")) if r.get("speaker") else ""
            rec = str(r.get("recording", "")) if r.get("recording") else ""
            nt = norm_text(r.get("text") or r.get("reference") or "")
            h = str(r.get("audio_sha256", "")) if r.get("audio_sha256") else ""
            room = str(r.get("room", "")) if r.get("room") else ""
            if cid and cid in banned.clip_ids:
                errors.append(f"{pool_name} clip_id {cid!r} overlaps {label}")
            if spk and spk in banned.speakers:
                errors.append(f"{pool_name} speaker {spk!r} overlaps {label}")
            if rec and rec in banned.recordings:
                errors.append(f"{pool_name} recording {rec!r} overlaps {label}")
            if nt and nt in banned.sentences:
                errors.append(f"{pool_name} sentence {nt[:60]!r} overlaps {label}")
            if h and h in banned.audio_hashes:
                errors.append(f"{pool_name} audio_sha256 {h[:12]} overlaps {label}")
            if room and room in banned.rir_rooms:
                errors.append(f"{pool_name} rir_room {room!r} overlaps {label}")

    all_pools = [
        ("owner", owner_clips),
        ("bystander", bystander_clips),
        ("enrollment", enrollment_clips),
        ("noise", noise_clips),
        ("rir", rir_clips),
    ]
    for pname, rows in all_pools:
        check_against(pname, rows, exclusions, "exclusions (train/legacy)")
        if other_split is not None:
            check_against(pname, rows, other_split, "other_split (dev/sealed)")

    # Owner speakers MUST be strictly disjoint from bystander speakers.
    owner_speakers = {str(r["speaker"]) for r in owner_clips if r.get("speaker")}
    bystander_speakers = {str(r["speaker"]) for r in bystander_clips if r.get("speaker")}
    overlap_spk = sorted(owner_speakers & bystander_speakers)
    if overlap_spk:
        errors.append(f"Owner/bystander speaker overlap: {overlap_spk[:5]} ({len(overlap_spk)} total)")

    # Owner sentences MUST be strictly disjoint from bystander sentences.
    owner_sents = {norm_text(r.get("text") or r.get("reference") or "") for r in owner_clips} - {""}
    bystander_sents = {norm_text(r.get("text") or r.get("reference") or "") for r in bystander_clips} - {""}
    overlap_sent = sorted(owner_sents & bystander_sents)
    if overlap_sent:
        errors.append(f"Owner/bystander sentence overlap: {len(overlap_sent)} shared sentences")

    # Enrollment utterances MUST NEVER appear in test owner clips (same speaker OK, same utterance FORBIDDEN).
    enroll_ids = {str(r["id"]) for r in enrollment_clips}
    owner_ids = {str(r["id"]) for r in owner_clips}
    overlap_enr = sorted(enroll_ids & owner_ids)
    if overlap_enr:
        errors.append(f"Enrollment utterance leaked into owner test pool: {overlap_enr[:5]}")
    enroll_sents = {norm_text(r.get("text") or r.get("reference") or "") for r in enrollment_clips} - {""}
    overlap_enr_sents = sorted(enroll_sents & owner_sents)
    if overlap_enr_sents:
        errors.append(f"Enrollment sentence leaked into owner test pool: {len(overlap_enr_sents)} shared")

    if errors:
        raise DisjointnessError("Disjointness violation(s):\n  - " + "\n  - ".join(errors[:20]))

    return {
        "owner_speakers": len(owner_speakers),
        "bystander_speakers": len(bystander_speakers),
        "owner_sentences": len(owner_sents),
        "bystander_sentences": len(bystander_sents),
        "enrollment_clips": len(enrollment_clips),
        "noise_recordings": len({str(r.get("recording") or r["id"]) for r in noise_clips}),
        "rir_rooms": len({str(r.get("room") or r["id"]) for r in rir_clips}),
    }


def partition_owner_bystander_enroll(
    clips: list[dict],
    *,
    owner_fraction: float = 0.70,
    enroll_per_speaker: int = 2,
    rng: np.random.Generator,
) -> tuple[list[dict], list[dict], dict[str, list[dict]]]:
    """Deterministically partition a language pool into disjoint owners, bystanders, and enrollments."""
    by_speaker: dict[str, list[dict]] = {}
    no_speaker: list[dict] = []
    for c in clips:
        spk = c.get("speaker")
        if spk:
            by_speaker.setdefault(str(spk), []).append(c)
        else:
            no_speaker.append(c)

    owners: list[dict] = []
    bystanders: list[dict] = []
    enrollments: dict[str, list[dict]] = {}

    if by_speaker:
        speakers = sorted(by_speaker.keys())
        order = rng.permutation(len(speakers))
        n_owner_spk = max(1, min(len(speakers) - 1, int(round(len(speakers) * owner_fraction)))) if len(speakers) > 1 else 1
        owner_spks = {speakers[int(i)] for i in order[:n_owner_spk]}
        for spk in speakers:
            utts = sorted(by_speaker[spk], key=lambda r: str(r["id"]))
            if spk in owner_spks:
                # Reserve first K utterances strictly for enrollment when speaker has >= K+1 clips.
                k = min(enroll_per_speaker, max(0, len(utts) - 1))
                if k > 0:
                    enrollments[spk] = utts[:k]
                    owners.extend(utts[k:])
                else:
                    owners.extend(utts)
            else:
                bystanders.extend(utts)
    else:
        # Sentence-grouped split for corpora without speaker IDs (e.g. FLEURS).
        by_sent: dict[str, list[dict]] = {}
        for c in no_speaker:
            by_sent.setdefault(norm_text(c.get("text") or c.get("reference") or c["id"]), []).append(c)
        sents = sorted(by_sent.keys())
        order = rng.permutation(len(sents))
        n_owner_s = max(1, min(len(sents) - 1, int(round(len(sents) * owner_fraction)))) if len(sents) > 1 else 1
        for idx, s_idx in enumerate(order):
            bucket = owners if idx < n_owner_s else bystanders
            bucket.extend(by_sent[sents[int(s_idx)]])

    return owners, bystanders, enrollments


def build_enrollments(
    enroll_by_speaker: dict[str, list[dict]],
    out_dir: Path,
    target_seconds: float = 12.0,
) -> dict[str, dict]:
    """Concatenate reserved clean utterances per owner speaker into one enrollment WAV."""
    enr_dir = out_dir / "enrollments"
    enr_dir.mkdir(parents=True, exist_ok=True)
    pause = np.zeros(int(0.25 * SAMPLE_RATE), dtype=np.float32)
    index: dict[str, dict] = {}
    for spk in sorted(enroll_by_speaker):
        parts: list[np.ndarray] = []
        used_ids: list[str] = []
        total = 0
        for row in enroll_by_speaker[spk]:
            wav = read_wav_mono16k(Path(row["path"]))
            parts.append(wav)
            parts.append(pause)
            used_ids.append(str(row["id"]))
            total += len(wav) + len(pause)
            if total >= int(target_seconds * SAMPLE_RATE):
                break
        if not parts:
            continue
        audio = np.concatenate(parts)
        safe_spk = re.sub(r"[^a-zA-Z0-9._-]+", "_", spk)
        out_path = enr_dir / f"{safe_spk}.wav"
        digest, frames = write_wav_mono16k(out_path, audio)
        index[spk] = {
            "enrollment_id": safe_spk,
            "speaker": spk,
            "relpath": f"enrollments/{safe_spk}.wav",
            "audio_sha256": digest,
            "frames": frames,
            "seconds": round(frames / SAMPLE_RATE, 4),
            "source_ids": used_ids,
        }
    return index


class BenchmarkBuilder:
    """Constructs all Crowded-Rooms benchmark suites deterministically."""

    def __init__(
        self,
        *,
        config: dict,
        split: str,
        out_dir: Path,
        exclusions: ExclusionSet,
        other_split: ExclusionSet | None = None,
        allow_synthetic_rir: bool = False,
        include_local_esc50: bool = False,
        scale_counts: dict[str, int] | None = None,
    ) -> None:
        if split not in ("sealed", "dev"):
            raise ValueError(f"split must be 'sealed' or 'dev', got {split!r}")
        self.config = config
        self.split = split
        self.out_dir = out_dir
        self.seed = SEALED_SEED if split == "sealed" else DEV_SEED
        self.rng = np.random.default_rng(self.seed)
        self.exclusions = exclusions
        self.other_split = other_split
        self.allow_synthetic_rir = allow_synthetic_rir
        self.include_local_esc50 = include_local_esc50
        self.scale_counts = scale_counts or {}

        self.audio_cache: dict[str, np.ndarray] = {}
        self.rir_pool: list[dict] = []
        self.noise_pool: list[dict] = []
        self.ambience_pool: list[dict] = []
        self.local_esc50_pool: list[dict] = []
        self.speech_owners: dict[str, list[dict]] = {}
        self.speech_bystanders: dict[str, list[dict]] = {}
        self.enrollments: dict[str, dict] = {}
        self.disjoint_cert: dict = {}

    def _read(self, path: str) -> np.ndarray:
        if path not in self.audio_cache:
            self.audio_cache[path] = read_wav_mono16k(Path(path))
        return self.audio_cache[path]

    def _target_count(self, suite_name: str) -> int:
        if suite_name in self.scale_counts:
            return self.scale_counts[suite_name]
        spec = SUITE_BY_NAME[suite_name]
        return spec.sealed_clips if self.split == "sealed" else spec.dev_clips

    def _pick_rir(self) -> tuple[np.ndarray | None, str]:
        if not self.rir_pool:
            return None, "synthetic"
        row = self.rir_pool[int(self.rng.integers(0, len(self.rir_pool)))]
        return self._read(row["path"]), str(row.get("room") or row["id"])

    def _make_cafe_crowd(
        self,
        n_samples: int,
        lang_counts: dict[str, int],
        ambience_rel_db: float = -6.0,
    ) -> tuple[np.ndarray, list[dict], list[str]]:
        """Mix 4 far-field talkers (convolved with held-out RIRs) + optional cafe ambience."""
        crowd = np.zeros(n_samples, dtype=np.float64)
        bg_meta: list[dict] = []
        rir_rooms: list[str] = []
        for lang, count in lang_counts.items():
            pool = self.speech_bystanders.get(lang) or []
            if not pool:
                raise ValueError(f"Empty bystander pool for language {lang!r}")
            idxs = self.rng.choice(len(pool), size=count, replace=len(pool) < count)
            for idx in idxs:
                clip = pool[int(idx)]
                raw = loop_crop(self._read(clip["path"]), n_samples, self.rng)
                rir, room = self._pick_rir()
                rir_rooms.append(room)
                far_voice = apply_rir(raw, rir, self.rng, allow_synthetic_rir=self.allow_synthetic_rir)
                r_v = rms(far_voice)
                if r_v > 1e-8:
                    gain = 10.0 ** (float(self.rng.uniform(-3.0, 3.0)) / 20.0)
                    crowd += (far_voice / r_v) * gain
                bg_meta.append({
                    "id": clip["id"],
                    "speaker": clip.get("speaker"),
                    "language": lang,
                    "text": clip.get("text") or clip.get("reference") or "",
                })
        if self.ambience_pool:
            amb_row = self.ambience_pool[int(self.rng.integers(0, len(self.ambience_pool)))]
            amb = loop_crop(self._read(amb_row["path"]), n_samples, self.rng)
            crowd_f = crowd.astype(np.float32)
            if rms(crowd_f) > 1e-8 and rms(amb) > 1e-8:
                crowd += scale_to_snr(crowd_f, amb, -ambience_rel_db).astype(np.float64)
        return crowd.astype(np.float32), bg_meta, sorted(set(rir_rooms))

    def load_and_verify_sources(self) -> None:
        """Load every configured source JSONL, enforce licenses and strict disjointness."""
        speech_cfg: dict[str, list[str]] = self.config.get("speech", {})
        all_owner: list[dict] = []
        all_bystander: list[dict] = []
        all_enroll: list[dict] = []
        enroll_by_spk: dict[str, list[dict]] = {}

        for lang in sorted(speech_cfg):
            raw_pool: list[dict] = []
            for p in speech_cfg[lang]:
                raw_pool.extend(load_jsonl_pool(Path(p)))
            owners, bystanders, enr = partition_owner_bystander_enroll(
                raw_pool,
                owner_fraction=float(self.config.get("owner_fraction", 0.70)),
                enroll_per_speaker=int(self.config.get("enroll_per_speaker", 2)),
                rng=self.rng,
            )
            self.speech_owners[lang] = owners
            self.speech_bystanders[lang] = bystanders
            all_owner.extend(owners)
            all_bystander.extend(bystanders)
            for spk, rows in enr.items():
                enroll_by_spk[spk] = rows
                all_enroll.extend(rows)

        for p in self.config.get("noise", []):
            self.noise_pool.extend(load_jsonl_pool(Path(p)))
        for p in self.config.get("ambience", []):
            self.ambience_pool.extend(load_jsonl_pool(Path(p)))
        if not self.ambience_pool:
            self.ambience_pool = list(self.noise_pool)
        for p in self.config.get("rirs", []):
            self.rir_pool.extend(load_jsonl_pool(Path(p)))
        if self.include_local_esc50:
            for p in self.config.get("local_esc50", []):
                self.local_esc50_pool.extend(load_jsonl_pool(Path(p), allow_local_nc=True))

        # Check passive real-room hold pools (SVQ, AMI) for license cleanliness too.
        for key in ("svq_en", "svq_ru", "ami_sdm"):
            for p in self.config.get(key, []):
                load_jsonl_pool(Path(p))

        self.disjoint_cert = verify_disjointness(
            exclusions=self.exclusions,
            owner_clips=all_owner,
            bystander_clips=all_bystander,
            enrollment_clips=all_enroll,
            noise_clips=self.noise_pool,
            rir_clips=self.rir_pool,
            other_split=self.other_split,
        )
        self.enrollments = build_enrollments(enroll_by_spk, self.out_dir)

    def _emit_clip(
        self,
        suite_name: str,
        clip_id: str,
        samples: np.ndarray,
        meta: dict,
    ) -> dict:
        relpath = f"audio/{suite_name}/{clip_id}.wav"
        digest, frames = write_wav_mono16k(self.out_dir / relpath, samples)
        row = {
            "id": clip_id,
            "suite": suite_name,
            "relpath": relpath,
            "audio_sha256": digest,
            "frames": frames,
            "seconds": round(frames / SAMPLE_RATE, 4),
            **meta,
        }
        return row

    def _enr_fields(self, speaker: str | None) -> dict:
        if speaker and speaker in self.enrollments:
            e = self.enrollments[speaker]
            return {
                "enrollment_id": e["enrollment_id"],
                "enrollment_relpath": e["relpath"],
                "enrollment_sha256": e["audio_sha256"],
            }
        return {}

    def _pick_owner_seq(self, lang: str, count: int) -> list[dict]:
        pool = self.speech_owners.get(lang) or []
        if not pool:
            raise ValueError(f"Empty owner pool for language {lang!r}")
        order = self.rng.permutation(len(pool))
        out = [pool[int(order[i % len(order)])] for i in range(count)]
        return out

    def build_cafe(self, suite_name: str, lang: str) -> list[dict]:
        count = self._target_count(suite_name)
        if count <= 0:
            return []
        other = "ru" if lang == "en" else "en"
        lang_counts = {lang: 2, other: 2} if self.speech_bystanders.get(other) else {lang: 4}
        owners = self._pick_owner_seq(lang, count)
        rows = []
        for i, clip in enumerate(owners):
            snr_db = 5.0 if i < count // 2 else 0.0
            sig = self._read(clip["path"])
            crowd, bg, rooms = self._make_cafe_crowd(len(sig), lang_counts)
            scaled = scale_to_snr(sig, crowd, snr_db)
            mix = peak_normalize_mix(sig, scaled)
            ref = clip.get("text") or clip.get("reference") or ""
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                mix,
                {
                    "language": lang,
                    "reference": ref,
                    "sentence": ref,
                    "speaker": clip.get("speaker"),
                    "source": clip.get("source"),
                    "source_id": clip["id"],
                    "license": clip["license"],
                    "snr_db": snr_db,
                    "background": bg,
                    "bystander_speakers": sorted({b["speaker"] for b in bg if b.get("speaker")}),
                    "rir_rooms": rooms,
                    **self._enr_fields(clip.get("speaker")),
                },
            ))
        return rows

    def build_talkover(self, suite_name: str, lang: str) -> list[dict]:
        count = self._target_count(suite_name)
        if count <= 0:
            return []
        byst_pool = self.speech_bystanders.get(lang) or []
        if not byst_pool:
            raise ValueError(f"Empty bystander pool for {lang!r}")
        owners = self._pick_owner_seq(lang, count)
        rows = []
        for i, clip in enumerate(owners):
            snr_db = round(float(self.rng.uniform(-5.0, 0.0)), 2)
            sig = self._read(clip["path"])
            bclip = byst_pool[int(self.rng.integers(0, len(byst_pool)))]
            braw = loop_crop(self._read(bclip["path"]), len(sig), self.rng)
            scaled = scale_to_snr(sig, braw, snr_db)
            mix = peak_normalize_mix(sig, scaled)
            ref = clip.get("text") or clip.get("reference") or ""
            bg = [{"id": bclip["id"], "speaker": bclip.get("speaker"), "language": lang,
                   "text": bclip.get("text") or bclip.get("reference") or ""}]
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                mix,
                {
                    "language": lang,
                    "reference": ref,
                    "sentence": ref,
                    "speaker": clip.get("speaker"),
                    "source": clip.get("source"),
                    "source_id": clip["id"],
                    "license": clip["license"],
                    "snr_db": snr_db,
                    "background": bg,
                    "bystander_speakers": [bclip["speaker"]] if bclip.get("speaker") else [],
                    **self._enr_fields(clip.get("speaker")),
                },
            ))
        return rows

    def build_pause_crowd(self, suite_name: str, lang: str) -> list[dict]:
        count = self._target_count(suite_name)
        if count <= 0:
            return []
        other = "ru" if lang == "en" else "en"
        lang_counts = {lang: 2, other: 2} if self.speech_bystanders.get(other) else {lang: 4}
        owners = self._pick_owner_seq(lang, count)
        rows = []
        for i, ref_owner in enumerate(owners):
            dur_s = round(float(self.rng.uniform(6.0, 14.0)), 2)
            n_samples = int(dur_s * SAMPLE_RATE)
            crowd, bg, rooms = self._make_cafe_crowd(n_samples, lang_counts)
            # Scale crowd to realistic room RMS (~ -22 dBFS, matching owner-free pause level).
            r_c = rms(crowd)
            if r_c > 1e-8:
                target_rms = 10.0 ** (float(self.rng.uniform(-26.0, -18.0)) / 20.0)
                crowd = np.clip(crowd * (target_rms / r_c), -0.95, 0.95).astype(np.float32)
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                crowd,
                {
                    "language": lang,
                    "reference": "",
                    "speaker": ref_owner.get("speaker"),
                    "recording": bg[0]["id"] if bg else f"{suite_name}-{i:04d}",
                    "license": "CC-BY-4.0",
                    "background": bg,
                    "bystander_speakers": sorted({b["speaker"] for b in bg if b.get("speaker")}),
                    "rir_rooms": rooms,
                    **self._enr_fields(ref_owner.get("speaker")),
                },
            ))
        return rows

    def build_bystander_only(self, suite_name: str, lang: str) -> list[dict]:
        count = self._target_count(suite_name)
        if count <= 0:
            return []
        byst_pool = self.speech_bystanders.get(lang) or []
        owners = self._pick_owner_seq(lang, count)
        rows = []
        for i, ref_owner in enumerate(owners):
            bclip = byst_pool[i % len(byst_pool)]
            braw = self._read(bclip["path"])
            rir, room = self._pick_rir()
            bfar = apply_rir(braw, rir, self.rng, allow_synthetic_rir=self.allow_synthetic_rir)
            r_b = rms(bfar)
            if r_b > 1e-8:
                target_rms = 10.0 ** (float(self.rng.uniform(-24.0, -14.0)) / 20.0)
                bfar = np.clip(bfar * (target_rms / r_b), -0.95, 0.95).astype(np.float32)
            bg = [{"id": bclip["id"], "speaker": bclip.get("speaker"), "language": lang,
                   "text": bclip.get("text") or bclip.get("reference") or ""}]
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                bfar,
                {
                    "language": lang,
                    "reference": "",
                    "speaker": bclip.get("speaker") or bclip["id"],
                    "owner_speaker": ref_owner.get("speaker"),
                    "source": bclip.get("source"),
                    "source_id": bclip["id"],
                    "license": bclip["license"],
                    "background": bg,
                    "bystander_speakers": [bclip["speaker"]] if bclip.get("speaker") else [],
                    "rir_rooms": [room],
                    **self._enr_fields(ref_owner.get("speaker")),
                },
            ))
        return rows

    def build_ramble_pause(self, suite_name: str, lang: str) -> list[dict]:
        """Signature suite: Owner speaks -> pauses 2-5 s with active cafe voices -> Owner resumes."""
        count = self._target_count(suite_name)
        if count <= 0:
            return []
        other = "ru" if lang == "en" else "en"
        lang_counts = {lang: 2, other: 2} if self.speech_bystanders.get(other) else {lang: 4}
        byst_pool = self.speech_bystanders.get(lang) or []

        # Group owner clips by speaker so segment 1 & segment 2 ALWAYS come from the SAME owner!
        by_spk: dict[str, list[dict]] = {}
        for c in self.speech_owners[lang]:
            by_spk.setdefault(str(c.get("speaker") or c["id"]), []).append(c)
        multi_spks = [s for s in sorted(by_spk) if len(by_spk[s]) >= 2]
        if not multi_spks:
            # Fallback if corpus has no multi-utterance speakers: pair adjacent clips cleanly.
            multi_spks = sorted(by_spk)

        rows = []
        for i in range(count):
            spk = multi_spks[i % len(multi_spks)]
            utts = by_spk[spk]
            u1 = utts[(2 * (i // len(multi_spks))) % len(utts)]
            u2 = utts[(2 * (i // len(multi_spks)) + 1) % len(utts)]
            w1 = self._read(u1["path"])
            w2 = self._read(u2["path"])
            pause_s = round(float(self.rng.uniform(2.0, 5.0)), 2)
            pause_n = int(pause_s * SAMPLE_RATE)

            # Owner track: seg1 + exact silence pause + seg2
            owner_track = np.concatenate([w1, np.zeros(pause_n, dtype=np.float32), w2])
            pause_start_s = round(len(w1) / SAMPLE_RATE, 4)
            pause_end_s = round((len(w1) + pause_n) / SAMPLE_RATE, 4)

            # Cafe crowd continuously underneath the full rambling take (+5 dB SNR relative to owner)
            crowd, bg, rooms = self._make_cafe_crowd(len(owner_track), lang_counts)
            # Also layer one nearby bystander speaking prominently right across the pause window!
            bclip = byst_pool[int(self.rng.integers(0, len(byst_pool)))]
            braw = loop_crop(self._read(bclip["path"]), pause_n, self.rng)
            rir, broom = self._pick_rir()
            bfar = apply_rir(braw, rir, self.rng, allow_synthetic_rir=self.allow_synthetic_rir)
            pause_bystander = np.zeros(len(owner_track), dtype=np.float32)
            pause_bystander[len(w1): len(w1) + pause_n] = bfar

            owner_active = np.concatenate([w1, w2])
            bg_total = scale_to_snr(owner_active, crowd, 5.0) + scale_to_snr(owner_active, pause_bystander, 3.0)
            mix = peak_normalize_mix(owner_track, bg_total)

            t1 = (u1.get("text") or u1.get("reference") or "").strip()
            t2 = (u2.get("text") or u2.get("reference") or "").strip()
            owner_ref = f"{t1} {t2}".strip()
            byst_meta = bg + [{
                "id": bclip["id"],
                "speaker": bclip.get("speaker"),
                "language": lang,
                "text": bclip.get("text") or bclip.get("reference") or "",
                "in_pause": True,
            }]
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                mix,
                {
                    "language": lang,
                    "reference": owner_ref,
                    "owner_segments": [
                        {"start_s": 0.0, "end_s": pause_start_s, "text": t1, "source_id": u1["id"]},
                        {"start_s": pause_end_s, "end_s": round(len(owner_track) / SAMPLE_RATE, 4),
                         "text": t2, "source_id": u2["id"]},
                    ],
                    "pause_start_s": pause_start_s,
                    "pause_end_s": pause_end_s,
                    "pause_seconds": pause_s,
                    "speaker": u1.get("speaker"),
                    "source": u1.get("source"),
                    "license": u1["license"],
                    "snr_db": 5.0,
                    "background": byst_meta,
                    "bystander_speakers": sorted({b["speaker"] for b in byst_meta if b.get("speaker")}),
                    "rir_rooms": sorted(set(rooms + [broom])),
                    **self._enr_fields(u1.get("speaker")),
                },
            ))
        return rows

    def build_sounds(self, suite_name: str, pool: list[dict], *, local_only: bool = False) -> list[dict]:
        count = self._target_count(suite_name)
        if count <= 0 or not pool:
            return []
        order = self.rng.permutation(len(pool))
        rows = []
        for i in range(count):
            clip = pool[int(order[i % len(order)])]
            wav = self._read(clip["path"])
            # Slice 2-10 s window deterministically if recording is longer than 10 s.
            max_n = int(10.0 * SAMPLE_RATE)
            if len(wav) > max_n:
                dur_n = int(float(self.rng.uniform(3.0, 10.0)) * SAMPLE_RATE)
                start = int(self.rng.integers(0, len(wav) - dur_n + 1))
                wav = wav[start: start + dur_n]
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                wav,
                {
                    "language": None,
                    "reference": "",
                    "recording": str(clip.get("recording") or clip["id"]),
                    "source": clip.get("source"),
                    "source_id": clip["id"],
                    "license": clip["license"],
                    "local_only": local_only,
                },
            ))
        return rows

    def build_short_quiet(self, suite_name: str) -> list[dict]:
        """Balanced 1/3 clean short replies + 1/3 cafe-noisy short replies + 1/3 short noise/crowd silence."""
        total = self._target_count(suite_name)
        if total <= 0:
            return []
        per_sub = total // 3
        langs = [l for l in ("en", "ru") if self.speech_owners.get(l)]
        short_pool: list[tuple[str, dict]] = []
        for lang in langs:
            # Prefer naturally short 1-3 word utterances; fallback to shortest available utterances.
            cands = sorted(
                self.speech_owners[lang],
                key=lambda r: (abs(len(norm_text(r.get("text") or r.get("reference") or "").split()) - 2), r["id"]),
            )
            for c in cands:
                short_pool.append((lang, c))

        rows = []
        idx = 0
        # 1. Clean short replies (padded with 0.3 s quiet context)
        pad = np.zeros(int(0.30 * SAMPLE_RATE), dtype=np.float32)
        for i in range(per_sub):
            lang, clip = short_pool[i % len(short_pool)]
            wav = np.concatenate([pad, self._read(clip["path"]), pad])
            ref = clip.get("text") or clip.get("reference") or ""
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-clean-{i:04d}",
                wav,
                {
                    "subsuite": "clean_reply",
                    "language": lang,
                    "reference": ref,
                    "speaker": clip.get("speaker"),
                    "source": clip.get("source"),
                    "source_id": clip["id"],
                    "license": clip["license"],
                },
            ))
            idx += 1

        # 2. Cafe-noisy short replies (+5 dB SNR)
        for i in range(per_sub):
            lang, clip = short_pool[(per_sub + i) % len(short_pool)]
            wav = np.concatenate([pad, self._read(clip["path"]), pad])
            other = "ru" if lang == "en" else "en"
            lc = {lang: 2, other: 2} if self.speech_bystanders.get(other) else {lang: 4}
            crowd, bg, rooms = self._make_cafe_crowd(len(wav), lc)
            mix = peak_normalize_mix(wav, scale_to_snr(wav, crowd, 5.0))
            ref = clip.get("text") or clip.get("reference") or ""
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-noisy-{i:04d}",
                mix,
                {
                    "subsuite": "noisy_reply",
                    "language": lang,
                    "reference": ref,
                    "speaker": clip.get("speaker"),
                    "source": clip.get("source"),
                    "source_id": clip["id"],
                    "license": clip["license"],
                    "snr_db": 5.0,
                    "background": bg,
                    "rir_rooms": rooms,
                },
            ))
            idx += 1

        # 3. Short pure-noise/crowd silence (1.5-4.0 s)
        for i in range(total - 2 * per_sub):
            dur_n = int(float(self.rng.uniform(1.5, 4.0)) * SAMPLE_RATE)
            lang = langs[i % len(langs)]
            other = "ru" if lang == "en" else "en"
            lc = {lang: 2, other: 2} if self.speech_bystanders.get(other) else {lang: 4}
            crowd, bg, rooms = self._make_cafe_crowd(dur_n, lc)
            r_c = rms(crowd)
            if r_c > 1e-8:
                crowd = np.clip(crowd * (0.06 / r_c), -0.95, 0.95).astype(np.float32)
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-silence-{i:04d}",
                crowd,
                {
                    "subsuite": "silence",
                    "language": None,
                    "reference": "",
                    "recording": bg[0]["id"] if bg else f"{suite_name}-sil-{i:04d}",
                    "license": "CC-BY-4.0",
                    "background": bg,
                    "rir_rooms": rooms,
                },
            ))
        return rows

    def build_quiet(self, suite_name: str, lang: str) -> list[dict]:
        count = self._target_count(suite_name)
        if count <= 0 or not self.speech_owners.get(lang):
            return []
        owners = self._pick_owner_seq(lang, count)
        rows = []
        for i, clip in enumerate(owners):
            wav = self._read(clip["path"])
            ref = clip.get("text") or clip.get("reference") or ""
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                wav,
                {
                    "language": lang,
                    "reference": ref,
                    "sentence": ref,
                    "speaker": clip.get("speaker"),
                    "source": clip.get("source"),
                    "source_id": clip["id"],
                    "license": clip["license"],
                },
            ))
        return rows

    def build_codeswitch(self, suite_name: str, langs: tuple[str, ...]) -> list[dict]:
        count = self._target_count(suite_name)
        if count <= 0 or any(not self.speech_owners.get(l) for l in langs):
            return []
        pause = np.zeros(int(0.25 * SAMPLE_RATE), dtype=np.float32)
        rows = []
        for i in range(count):
            parts: list[np.ndarray] = []
            texts: list[str] = []
            src_ids: list[str] = []
            speakers: list[str] = []
            # Rotate starting language deterministically so every direction is balanced.
            rot = langs[i % len(langs):] + langs[: i % len(langs)]
            for lang in rot:
                pool = self.speech_owners[lang]
                clip = pool[int(self.rng.integers(0, len(pool)))]
                parts.append(self._read(clip["path"]))
                parts.append(pause)
                texts.append((clip.get("text") or clip.get("reference") or "").strip())
                src_ids.append(clip["id"])
                if clip.get("speaker"):
                    speakers.append(str(clip["speaker"]))
            wav = np.concatenate(parts[:-1])
            ref = " ".join(t for t in texts if t)
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                wav,
                {
                    "language": "multi",
                    "languages": list(rot),
                    "reference": ref,
                    "sentence": ref,
                    "speaker": speakers[0] if speakers else None,
                    "source_ids": src_ids,
                    "license": "CC-BY-4.0",
                },
            ))
        return rows

    def build_passthrough_real(self, suite_name: str, cfg_key: str, lang: str) -> list[dict]:
        count = self._target_count(suite_name)
        paths = self.config.get(cfg_key, [])
        if count <= 0 or not paths:
            return []
        pool: list[dict] = []
        for p in paths:
            pool.extend(load_jsonl_pool(Path(p)))
        selected = pool[:count]
        rows = []
        for i, clip in enumerate(selected):
            wav = self._read(clip["path"])
            ref = clip.get("text") or clip.get("reference") or ""
            rows.append(self._emit_clip(
                suite_name,
                f"{suite_name}-{i:04d}",
                wav,
                {
                    "language": lang,
                    "reference": ref,
                    "sentence": ref,
                    "speaker": clip.get("speaker"),
                    "recording": clip.get("recording"),
                    "source": clip.get("source"),
                    "source_id": clip["id"],
                    "license": clip["license"],
                },
            ))
        return rows

    def build_all(self, selected_suites: list[str] | None = None) -> dict:
        self.load_and_verify_sources()
        suites_out: dict[str, list[dict]] = {}
        wanted = set(selected_suites) if selected_suites else {s.name for s in SUITES}

        dispatch = {
            "CR-Cafe-EN": lambda: self.build_cafe("CR-Cafe-EN", "en"),
            "CR-Cafe-RU": lambda: self.build_cafe("CR-Cafe-RU", "ru"),
            "CR-TalkOver-EN": lambda: self.build_talkover("CR-TalkOver-EN", "en"),
            "CR-TalkOver-RU": lambda: self.build_talkover("CR-TalkOver-RU", "ru"),
            "CR-Pause-EN": lambda: self.build_pause_crowd("CR-Pause-EN", "en"),
            "CR-Pause-RU": lambda: self.build_pause_crowd("CR-Pause-RU", "ru"),
            "CR-Bystander-EN": lambda: self.build_bystander_only("CR-Bystander-EN", "en"),
            "CR-Bystander-RU": lambda: self.build_bystander_only("CR-Bystander-RU", "ru"),
            "CR-Ramble-Pause-EN": lambda: self.build_ramble_pause("CR-Ramble-Pause-EN", "en"),
            "CR-Ramble-Pause-RU": lambda: self.build_ramble_pause("CR-Ramble-Pause-RU", "ru"),
            "CR-Sounds-Open": lambda: self.build_sounds("CR-Sounds-Open", self.noise_pool, local_only=False),
            "CR-Short-Quiet": lambda: self.build_short_quiet("CR-Short-Quiet"),
            "H-Quiet-EN": lambda: self.build_quiet("H-Quiet-EN", "en"),
            "H-Quiet-RU": lambda: self.build_quiet("H-Quiet-RU", "ru"),
            "H-Switch-EN-RU": lambda: self.build_codeswitch("H-Switch-EN-RU", ("en", "ru")),
            "H-Switch-EN-RU-EL": lambda: self.build_codeswitch("H-Switch-EN-RU-EL", ("en", "ru", "el")),
            "H-Switch-EN-ES": lambda: self.build_codeswitch("H-Switch-EN-ES", ("en", "es")),
            "H-Switch-EN-DE": lambda: self.build_codeswitch("H-Switch-EN-DE", ("en", "de")),
            "H-Switch-EN-FR": lambda: self.build_codeswitch("H-Switch-EN-FR", ("en", "fr")),
            "H-Greek-Quiet": lambda: self.build_quiet("H-Greek-Quiet", "el"),
            "H-RealRoom-SVQ-EN": lambda: self.build_passthrough_real("H-RealRoom-SVQ-EN", "svq_en", "en"),
            "H-RealRoom-SVQ-RU": lambda: self.build_passthrough_real("H-RealRoom-SVQ-RU", "svq_ru", "ru"),
            "H-AMI-SDM": lambda: self.build_passthrough_real("H-AMI-SDM", "ami_sdm", "en"),
            "CR-Sounds-Local-ESC50": lambda: (
                self.build_sounds("CR-Sounds-Local-ESC50", self.local_esc50_pool, local_only=True)
                if self.include_local_esc50
                else []
            ),
        }

        for spec in SUITES:
            if spec.name not in wanted:
                continue
            rows = dispatch[spec.name]()
            if rows:
                suites_out[spec.name] = rows

        manifest = {
            "schema": SCHEMA_VERSION,
            "split": self.split,
            "seed": self.seed,
            "sample_rate": SAMPLE_RATE,
            "disjointness_certificate": self.disjoint_cert,
            "enrollments": self.enrollments,
            "suites": suites_out,
        }
        (self.out_dir / "manifest.json").write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

        # Public blind manifest: strips references, background texts, and all local_only suites.
        public_suites: dict[str, list[dict]] = {}
        for sname, rows in suites_out.items():
            if SUITE_BY_NAME[sname].local_only:
                continue
            public_suites[sname] = [
                {
                    "id": r["id"],
                    "suite": sname,
                    "relpath": r["relpath"],
                    "audio_sha256": r["audio_sha256"],
                    "frames": r["frames"],
                    "seconds": r["seconds"],
                    "language": r.get("language"),
                    **({k: r[k] for k in ("enrollment_id", "enrollment_relpath", "enrollment_sha256") if k in r}),
                }
                for r in rows
            ]
        public_manifest = {
            "schema": SCHEMA_VERSION,
            "split": self.split,
            "seed": self.seed,
            "sample_rate": SAMPLE_RATE,
            "enrollments": self.enrollments,
            "suites": public_suites,
        }
        (self.out_dir / "manifest.public.json").write_text(
            json.dumps(public_manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

        provenance = {
            "schema": SCHEMA_VERSION,
            "split": self.split,
            "seed": self.seed,
            "builder_sha256": sha256_file(Path(__file__)),
            "spec_sha256": sha256_file(HERE / "spec.py"),
            "disjointness_certificate": self.disjoint_cert,
            "suite_counts": {k: len(v) for k, v in suites_out.items()},
            "licenses_observed": sorted({
                r["license"] for rows in suites_out.values() for r in rows if r.get("license")
            }),
        }
        (self.out_dir / "provenance.json").write_text(
            json.dumps(provenance, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

        # SHA256SUMS.txt covers every WAV, enrollment, and manifest file in sorted path order.
        sum_lines: list[str] = []
        rel_files: list[str] = ["manifest.json", "manifest.public.json", "provenance.json"]
        for enr in self.enrollments.values():
            rel_files.append(enr["relpath"])
        for rows in suites_out.values():
            for r in rows:
                rel_files.append(r["relpath"])
        for rel in sorted(set(rel_files)):
            sum_lines.append(f"{sha256_file(self.out_dir / rel)}  {rel}")
        (self.out_dir / "SHA256SUMS.txt").write_text("\n".join(sum_lines) + "\n", encoding="utf-8")
        return manifest


def verify_output(out_dir: Path) -> dict:
    """Verify every SHA-256 in SHA256SUMS.txt, manifest.json, and manifest.public.json."""
    sums_path = out_dir / "SHA256SUMS.txt"
    if not sums_path.exists():
        raise FileNotFoundError(f"Missing {sums_path}")
    expected_sums: dict[str, str] = {}
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        digest, rel = line.split("  ", 1)
        p = out_dir / rel
        if not p.exists():
            raise ValueError(f"Missing file listed in SHA256SUMS.txt: {rel}")
        actual = sha256_file(p)
        if actual != digest:
            raise ValueError(f"SHA-256 mismatch for {rel}: expected {digest}, got {actual}")
        expected_sums[rel] = actual

    manifest = json.loads((out_dir / "manifest.json").read_text(encoding="utf-8"))
    public = json.loads((out_dir / "manifest.public.json").read_text(encoding="utf-8"))

    # Confirm public manifest has zero reference text and zero local_only suites.
    for sname, rows in public["suites"].items():
        if SUITE_BY_NAME[sname].local_only:
            raise ValueError(f"local_only suite {sname} leaked into manifest.public.json")
        for r in rows:
            if "reference" in r or "background" in r:
                raise ValueError(f"Ground-truth field leaked into manifest.public.json for {r['id']}")
            if expected_sums.get(r["relpath"]) != r["audio_sha256"]:
                raise ValueError(f"Public manifest hash mismatch for {r['id']}")

    # Confirm open suites contain only allowed licenses and exact clip digests.
    total_clips = 0
    for sname, rows in manifest["suites"].items():
        spec = SUITE_BY_NAME[sname]
        for r in rows:
            total_clips += 1
            validate_open_license(r["license"], allow_local_nc=spec.local_only)
            if expected_sums.get(r["relpath"]) != r["audio_sha256"]:
                raise ValueError(f"Manifest audio_sha256 mismatch for {r['id']}")
    return {"verified_files": len(expected_sums), "total_clips": total_clips, "suites": len(manifest["suites"])}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, help="JSON source inventory configuration")
    parser.add_argument("--split", choices=("sealed", "dev"), default="sealed")
    parser.add_argument("--out", type=Path, help="Output benchmark directory")
    parser.add_argument("--exclude", type=Path, nargs="*", default=[],
                        help="Training or legacy dev manifests to strictly exclude")
    parser.add_argument("--cross-check", type=Path,
                        help="Other split's manifest.json (e.g. dev) to enforce zero overlap")
    parser.add_argument("--suites", nargs="+", help="Optional subset of suite names to build")
    parser.add_argument("--allow-synthetic-rir", action="store_true",
                        help="Allow synthetic exponential RIRs when no RIRS_NOISES pool is configured")
    parser.add_argument("--include-local-esc50", action="store_true",
                        help="Also build local-only CR-Sounds-Local-ESC50 (never exported publicly)")
    parser.add_argument("--verify", type=Path, help="Verify an existing benchmark directory and exit")
    args = parser.parse_args(argv)

    if args.verify:
        res = verify_output(args.verify)
        print(json.dumps({"status": "ok", **res}))
        return 0

    if not args.config or not args.out:
        parser.error("--config and --out are required unless --verify is used")

    cfg = json.loads(args.config.read_text(encoding="utf-8"))
    exclusions = ExclusionSet.from_paths(args.exclude)
    other = ExclusionSet.from_paths([args.cross_check]) if args.cross_check else None
    builder = BenchmarkBuilder(
        config=cfg,
        split=args.split,
        out_dir=args.out,
        exclusions=exclusions,
        other_split=other,
        allow_synthetic_rir=args.allow_synthetic_rir,
        include_local_esc50=args.include_local_esc50,
    )
    manifest = builder.build_all(args.suites)
    summary = {k: len(v) for k, v in manifest["suites"].items()}
    print(json.dumps({"status": "built", "split": args.split, "suites": summary,
                      "disjointness": manifest["disjointness_certificate"]}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
