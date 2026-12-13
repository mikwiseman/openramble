#!/usr/bin/env python3
"""Stage the pinned public evaluation recordings for offline teacher inference."""
import argparse
import json
import os
import shutil
import tempfile
import wave
from pathlib import Path

from infer import MANIFEST, MEASURES, validate, verify
from judge import load_cohort, save, sha


def clip(root, measure, row):
    path = Path(row["path"]).resolve()
    if measure not in MEASURES or not path.is_relative_to(root.resolve()) or sha(path) != row["audio_sha256"]:
        raise ValueError("Unexpected recording")
    with wave.open(str(path)) as f:
        if (f.getframerate(), f.getnchannels(), f.getsampwidth()) != (16000, 1, 2):
            raise ValueError("Expected 16 kHz mono PCM16")
        frames = f.getnframes()
    return dict(measure=measure, id=row["id"], language=row["language"],
                audio_sha256=row["audio_sha256"], frames=frames)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("root", "floor-root", "out"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    if args.out.exists():
        parser.error("Choose a fresh output directory")
    os.umask(0o077)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    manifest, audio = [], {}
    for measure in MEASURES:
        for row in load_cohort(args.root, measure, args.floor_root):
            manifest.append(clip(args.root, measure, row))
            audio[row["audio_sha256"]] = row["path"]
    validate(manifest)
    with tempfile.TemporaryDirectory(dir=args.out.parent) as temp:
        stage = Path(temp) / "stage"
        target = stage / "audio"
        target.mkdir(parents=True)
        index = stage / "manifest.json"
        save(index, json.dumps(manifest, separators=(",", ":"), sort_keys=True))
        if sha(index) != MANIFEST:
            raise ValueError("Public allowlist changed")
        for digest, path in audio.items():
            shutil.copyfile(path, target / (digest + ".wav"))
        verify(target, {digest + ".wav": digest for digest in audio})
        stage.rename(args.out)
    print(f"{len(manifest)} verified recordings · {MANIFEST}")


if __name__ == "__main__":
    main()
