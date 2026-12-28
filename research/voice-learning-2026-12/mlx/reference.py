#!/usr/bin/env python3
"""Writes down what this code computes, so that the same lesson in Swift can be compared with it (Packages/LessonHelper, LessonNetTests/ReferenceTests.swift).

    MODEL=... CLIPS=... SPEAKER=... reference.py OUT.safetensors

The three shortest clips are enough. Lessons are taught in the last two blocks, which a common processor does in a minute.
"""
import json
import os
import sys
from pathlib import Path

import mlx.core as mx
import numpy as np

import crowd
import model
import teach

FIRST = 30


def main():
    clips = sorted(Path(os.environ["CLIPS"]).glob("*.wav"), key=lambda f: f.stat().st_size)[:3]
    ear, sounds = crowd.Ear(os.environ["SPEAKER"]), [model.sound(c) for c in clips]
    m = model.Model(os.environ["MODEL"])
    voices = [ear.voice(s) for s in sounds]
    out, says = {}, {"clips": [c.name for c in clips], "first": FIRST, "texts": [], "pieces": [], "prices": []}
    for i, s in enumerate(sounds):
        voice = voices[(i + 1) % 3]                 # with the lock on, it listens to somebody else
        out[f"voice.{i}"], out[f"curve.{i}"] = mx.array(voice), mx.array(ear.curve(s, voice))
        out[f"picture.{i}"], out[f"front.{i}"] = mx.array(m.mel(s)), m.front(s)
        out[f"encoded.{i}"] = m.through([out[f"front.{i}"]], range(m.blocks))[0]
        out[f"locked.{i}"] = m.through([out[f"front.{i}"]], range(m.blocks), [(out[f"voice.{i}"], out[f"curve.{i}"])])[0]
        ids = m.write(out[f"encoded.{i}"])
        says["pieces"].append(ids)
        says["texts"].append(m.text(ids))
        out[f"past.{i}"] = m.past(ids)
    pupil = teach.Pupil(m, m.blocks - FIRST)
    dice = np.random.default_rng(0)
    p = {k: mx.array(dice.normal(size=x.shape).astype("f4") * .02) for k, x in pupil.zeros().items()}
    both = lambda p: mx.stack([p["scale"], p["shift"]], 1)
    out["numbers"] = both(p)
    for i, s in enumerate(sounds):
        ids = m.ids(says["texts"][i])
        r = {"x": pupil.ready([s])[0], "past": m.past(ids), "near": None}
        price, slope = pupil.said(p, r, ids)
        says["prices"].append(price)
        out[f"said.{i}"] = both(slope)
        who = out[f"voice.{i}"], out[f"curve.{i}"]
        x = pupil.ready([s], [who])[0]
        clip = teach.Clip(x, pupil(pupil.zeros(), x, who, True).astype(mx.float16), who, True)
        out[f"moved.{i}"] = both(pupil.moved(p, clip, 7))
    step, now = teach.Steps(pupil.zeros()), pupil.zeros()
    for i in range(3):
        now = step(now, {"scale": out[f"said.{i}"][:, 0], "shift": out[f"said.{i}"][:, 1]})
    out["steps"] = both(now)
    mx.save_safetensors(sys.argv[1], {k: mx.contiguous(x.astype(mx.float32)) for k, x in out.items()}, {"says": json.dumps(says)})


if __name__ == "__main__":
    main()
