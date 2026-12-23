#!/usr/bin/env python3
"""Puts clips of other people into the one file that "Learn my voice" in the app holds the model on (Packages/LessonHelper, CompanyPack.swift).

    pack.py OUT.safetensors LESSONS TESTS

LESSONS, TESTS  folders that crowd.py made from different people: the first is heard between the lessons, the second tells afterwards whether Voice Lock
                still holds. Of the second only clips with the lock on are taken.
"""
import json
import sys
from pathlib import Path

import mlx.core as mx
import numpy as np

from model import sound


def main():
    out, *folders = map(Path, sys.argv[1:])
    arrays, clips = {}, []
    for folder, is_test in zip(folders, (False, True), strict=True):
        for f in sorted(folder.glob("*.wav")):
            there = f.with_suffix(".npz")
            if is_test and not there.exists():
                continue
            name = str(len(clips))
            arrays[name + ".sound"] = mx.array((sound(f) * 32768).astype("i2"))
            about = np.load(there) if there.exists() else None
            if about is not None:
                arrays[name + ".voice"], arrays[name + ".curve"] = mx.array(about["voice"]), mx.array(about["curve"])
            clips.append({"name": name, "isTest": is_test, "isEmpty": bool(about["empty"]) if about is not None else False})
    mx.save_safetensors(str(out), arrays, {"clips": json.dumps(clips)})
    for is_test in (False, True):
        some = [c for c in clips if c["isTest"] == is_test]
        print(f"{'tests' if is_test else 'lessons'}: {len(some)} clips, {sum(arrays[c['name'] + '.sound'].size for c in some) / 960000:.1f} min, "
              f"{sum(c['isEmpty'] for c in some)} of strangers alone")
    print(f"{out.stat().st_size / 1e6:.0f} MB")


if __name__ == "__main__":
    main()
