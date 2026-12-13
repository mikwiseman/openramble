#!/usr/bin/env python3
"""Stage small, deterministic, public FLEURS test subsets for the multilingual floor."""
from __future__ import annotations

import argparse
import csv
import io
import json
import sys
import tarfile
import time
from pathlib import Path
from urllib.request import urlopen

import numpy as np

from decode import key, save, sha
from judge import RESEARCH, gate

sys.path.insert(0, str(RESEARCH / "train/fetch"))
from sources import FLEURS, FLEURS_LANGUAGES  # noqa: E402
import crowd_conditions as crowd  # noqa: E402
import noise_conditions as noise  # noqa: E402

ROOT = f"https://huggingface.co/datasets/{FLEURS[0]}/resolve/{FLEURS[1]}/data"
LOCALES = [s for s in FLEURS_LANGUAGES if s not in ("en_us", "ru_ru")]


def select(stream, manifest, count):
    """Stop the stream at the first count distinct normalized test sentences."""
    seen = set()
    with tarfile.open(fileobj=stream, mode="r|gz") as archive:
        for entry in archive:
            name = Path(entry.name).name
            if name not in manifest or not entry.isfile():
                continue
            sentence = gate.CARD.norm(manifest[name])
            if not sentence or sentence in seen:
                continue
            seen.add(sentence)
            if entry.size > 16_000_000:
                raise ValueError("Unexpected audio size")
            yield name, manifest[name], archive.extractfile(entry).read()
            if len(seen) == count:
                return
    raise ValueError("Too few distinct test sentences")


def prepare(locale, folder):
    import soundfile as sf

    base = f"{ROOT}/{locale}"
    folder.mkdir(parents=True, exist_ok=True)
    file = folder / "test.json"
    if file.exists():
        rows = json.loads(file.read_text())
        if len(rows) == 50 and all(r["revision"] == FLEURS[1] and sha(folder / r["path"]) == r["audio_sha256"]
                                   for r in rows):
            return
        raise ValueError("Existing test subset needs inspection")
    with urlopen(f"{base}/test.tsv", timeout=60) as f:
        manifest = {r[1]: r[2] for r in csv.reader(io.TextIOWrapper(f, encoding="utf-8"),
                                                  delimiter="\t", quoting=csv.QUOTE_NONE)}
    rows = []
    with urlopen(f"{base}/audio/test.tar.gz", timeout=90) as f:
        for name, reference, data in select(f, manifest, 50):
            wav = folder / name
            signal, rate = sf.read(io.BytesIO(data))
            if rate != 16000 or signal.ndim != 1 or not signal.size:
                raise ValueError("Invalid source recording")
            sf.write(wav, signal, rate, subtype="PCM_16")
            rows.append(dict(id=f"{locale}-{wav.stem}", language=locale[:2], reference=reference,
                             path=name, audio_sha256=sha(wav), seconds=len(signal)/rate, revision=FLEURS[1]))
    save(file, json.dumps(rows, indent=1, ensure_ascii=False))
    print(locale, len(rows), key(rows), flush=True)


def quiet_aliases(rows, full):
    """Match the small and full FLEURS IDs only by audio bytes and verbatim text."""
    wanted = {r["audio_sha256"]: r["reference"] for r in rows}
    aliases = {}
    for clip in full:
        digest = clip["audio_sha256"]
        if digest in wanted:
            if digest in aliases or wanted[digest] != clip["reference"]:
                raise ValueError("Ambiguous FLEURS reference")
            aliases[digest] = clip["id"]
    if len(aliases) != len(rows):
        raise ValueError("Missing or repeated FLEURS clips")
    return aliases


def conditions(owner, speakers, rng):
    n = len(owner)
    room = []
    for voice in speakers:
        signal = crowd.far(crowd.fitted(voice, n, rng), rng)
        room.append(signal / noise.rms(signal) * 10 ** rng.uniform(-0.15, 0.15))
    result = {"N6": noise.at_level(owner, np.resize(speakers[0], n), 5)}
    for talk, pause, other in [("N1", "N3", sum(room)), ("N6a", "N5", room[0])]:
        background = crowd.under(owner, other, 5)
        result[talk], scale = crowd.mixed(owner, background)
        result[pause] = background * scale
    return result


def mixes(folder):
    """Fixed development-only mixes. FLEURS does not identify speakers."""
    rng = np.random.default_rng(20261213)
    for locale in ("el_gr", "he_il", "de_de", "fr_fr", "es_419"):
        base = folder / locale
        rows = json.loads((base / "test.json").read_text())
        if len(rows) != 50 or not all(sha(base / r["path"]) == r["audio_sha256"] for r in rows):
            raise ValueError("Missing or modified test clips")
        output = base / "noise"
        output.mkdir(exist_ok=True)
        manifests = {}
        for index, owner in enumerate(rows[:25]):
            neighbours = [rows[25 + (index + i) % 25] for i in (0, 7, 13, 19)]
            audio = [noise.read(str(base / row["path"])) for row in [owner, *neighbours]]
            for name, samples in conditions(audio[0], audio[1:], rng).items():
                file = output / f"{name}-{owner['id']}.wav"
                noise.write(file, samples)
                count = 4 if name in ("N1", "N3") else 1
                manifests.setdefault(name, []).append(dict(
                    id=file.stem, path=file.name, language=owner["language"], audio_sha256=sha(file),
                    seconds=len(samples) / noise.RATE, sentence=owner["reference"],
                    reference="" if name in ("N3", "N5") else owner["reference"],
                    background=[dict(id=r["id"], text=r["reference"]) for r in neighbours[:count]]))
        save(output / "inputs.json", json.dumps(manifests, ensure_ascii=False))
        print(locale, "noise", key(manifests), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--locales", nargs="+", choices=LOCALES, default=LOCALES)
    parser.add_argument("--mixes", action="store_true", help="Build multilingual mixes from the staged data")
    parser.add_argument("--quiet", type=Path, help="Local scorecard-inputs.json for the English and Russian floor")
    args = parser.parse_args()
    if args.quiet:
        data = json.loads(args.quiet.read_text())
        aliases = quiet_aliases(data["fleurs"], data["fleurs_full"])
        save(args.out / "quiet.json", json.dumps(data["fleurs"], ensure_ascii=False))
        save(args.out / "aliases.json", json.dumps(aliases))
        return
    if args.mixes:
        mixes(args.out)
        return
    failed = []
    for locale in args.locales:
        for attempt in range(3):
            try:
                prepare(locale, args.out / locale)
                break
            except OSError as exc:
                print(locale, type(exc).__name__, flush=True)
                time.sleep(2**attempt)
        else:
            failed.append(locale)
    if failed:
        sys.exit(f"Could not stage {failed}")


if __name__ == "__main__":
    main()
