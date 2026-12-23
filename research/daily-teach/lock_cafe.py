#!/usr/bin/env python3
"""lock_cafe: a large cafe test with Voice Lock on, made on this Mac. Only a test: nothing here may ever teach a model.

    lock_cafe.py RUSSIAN.tsv CLIPS LIBRISPEECH AMBIENCE.wav ROOMS_FOLDER OUT_FOLDER      sets/lock-large, which chooses
    lock_cafe.py RUSSIAN.tsv CLIPS ENGLISH.tsv AMBIENCE.wav ROOMS_FOLDER OUT_FOLDER      sets/lock-fresh, which has the last word

The mix is the one of the small set, made by the same code (research/crowded-rooms-2026-12/build_benchmark.py): the owner's clean sentence, behind it four
other people in real rooms (two of them in the owner's language) and the noise of a cafe, 5 dB under the owner in one half and just as loud in the other.
The owner's voice is learned from two or three other sentences. 800 clips in English and 800 in Russian, no sentence twice, and 200 and 200 where one other
person speaks and the owner is silent. The people of lock-large: the test parts of Common Voice 22 (CC0) and LibriSpeech (CC BY 4.0, openslr.org/12).
Those of lock-fresh are in no other test of ours: the part "other" of Common Voice 22, clips nobody has voted against, without the people of its train, dev
and test parts; behind the Russian owners speak people of the test part with one to three clips. The noise is the cafeteria of DEMAND, the rooms are the real ones of the REVERB challenge.
Needs numpy, scipy and ffmpeg.
"""
import csv
import json
import os
import subprocess
import sys
from functools import lru_cache
from pathlib import Path

import numpy as np
from scipy.signal import fftconvolve

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "crowded-rooms-2026-12"))
import build_benchmark as small  # noqa: E402

MANY, ALONE, SEED = 800, 200, 20261223


@lru_cache(1500)
def heard(path):
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-ac", "1", "-ar", "16000", "-f", "s16le", "-"], stdin=subprocess.DEVNULL, capture_output=True, check=True).stdout
    return np.frombuffer(out, "<i2")


def in_room(audio, room, rng, **_):
    k = room.astype(np.float64)
    return fftconvolve(audio.astype(np.float64), k / np.sqrt(np.sum(k * k)))[:len(audio)].astype(np.float32)


def sound(path):
    return heard(path).astype(np.float32) / 32768


def common_voice(table, folder):
    for r in csv.DictReader(open(table, encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE):
        yield {"id": r["path"][:-4], "path": str(Path(folder) / r["path"]), "speaker": "cv" + r["client_id"][:16], "text": r["sentence"], "license": "CC0-1.0"}


def english(folder):
    for f in sorted(Path(folder).glob("**/*.trans.txt")):
        for line in f.read_text(encoding="utf-8").splitlines():
            i, text = line.split(" ", 1)
            yield {"id": i, "path": str(f.parent / f"{i}.flac"), "speaker": "ls" + i.split("-")[0], "text": text.capitalize(), "license": "CC-BY-4.0"}


def once(rows, rng):
    """Each sentence once, and at most as many clips of a person as are needed, so that many people are heard."""
    seen, people = set(), {}
    for i in rng.permutation(len(rows)):
        r = rows[i]
        if small.norm_text(r["text"]) not in seen and Path(r["path"]).exists():
            seen.add(small.norm_text(r["text"]))
            people.setdefault(r["speaker"], []).append(r)
    return [r for rs in people.values() if len(rs) > 3 for r in rs[:3 + 2 * MANY // len(people) + 1]]


def apart(rows, rng):
    """For lock-fresh: owners are people with more than three clips, everyone else stands behind them, so that few people make many clips."""
    seen, people = set(), {}
    for i in rng.permutation(len(rows)):
        r = rows[i]
        if small.norm_text(r["text"]) not in seen and Path(r["path"]).exists():
            seen.add(small.norm_text(r["text"]))
            people.setdefault(r["speaker"], []).append(r)
    first = [(n, r) for rs in people.values() if len(rs) > 3 for n, r in enumerate(rs[3:])]         # everyone's first sentence before anyone's second
    owners = [r for _, r in sorted(first, key=lambda x: x[0])[:MANY]]
    return owners, [r for rs in people.values() if len(rs) <= 3 for r in rs], {r["speaker"]: people[r["speaker"]][:3] for r in owners}


def main(table, clips, libri, ambience, rooms, to):
    small.read_wav_mono16k, small.apply_rir = sound, in_room
    to = Path(to).resolve()
    b = small.BenchmarkBuilder(config={}, split="dev", out_dir=to, exclusions=None)
    fresh = Path(libri).is_file()
    b.rng, b._read = np.random.default_rng(SEED + fresh), sound
    b.rir_pool = [{"id": p.stem, "path": str(p)} for p in sorted(Path(rooms).glob("*_rir_*.wav"))]
    b.ambience_pool = [{"id": "cafeteria", "path": str(ambience)}]
    learned = {}
    for lang, rows in (("en", list(common_voice(libri, clips) if fresh else english(libri))), ("ru", list(common_voice(table, clips)))):
        owners, others, own = apart(rows, b.rng) if fresh else small.partition_owner_bystander_enroll(once(rows, b.rng), enroll_per_speaker=3, rng=b.rng)
        b.speech_owners[lang], b.speech_bystanders[lang] = owners, [others[i] for i in b.rng.permutation(len(others))[:600]]
        learned.update(own)
        print(lang, len(owners), "sentences of", len({r["speaker"] for r in owners}), "owners,", len({r["speaker"] for r in b.speech_bystanders[lang]}), "other people", flush=True)
    b.enrollments = small.build_enrollments(learned, to)
    out = []
    for lang in ("en", "ru"):
        have = len(b.speech_owners[lang])
        assert fresh or have >= MANY, "too few sentences"
        for group, make, many in (("cafe", b.build_cafe, min(MANY, have)), ("strangers", b.build_bystander_only, ALONE)):
            b.scale_counts[name := f"L{'F' if fresh else 'C'}-{group}-{lang}"] = many
            for r in make(name, lang):
                out.append({"id": r["id"], "path": str(to / r["relpath"]), "owner": str(to / r["enrollment_relpath"]), "lang": lang, "text": r["reference"], "who": r["speaker"],
                            "group": group, "seconds": r["seconds"], **({"under": r["snr_db"]} if group == "cafe" else {})})
            print(name, "made", flush=True)
    (to / "clips.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in out), encoding="utf-8")
    print(len(out), "clips,", round(sum(r["seconds"] for r in out) / 60), "minutes")


if __name__ == "__main__":
    if len(sys.argv) != 7:
        raise SystemExit(__doc__)
    os.umask(0o077)
    main(*sys.argv[1:])
