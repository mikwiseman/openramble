#!/usr/bin/env python3
"""Is the take spoken by the person of the voice sample? Asked of two speaker models that have nothing to do with ours.  same_person.py MODEL_DIR SET_DIR [SET_DIR ...]
One account of Common Voice can hold several people. Then the lock leaves out a stranger, and the test calls it an owner's empty take.
The line: likeness under which 1 of 200 takes of people with sure labels falls (LibriSpeech, RuLS, Speech-MASSIVE). Another person = under the line for both models."""
import json, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import numpy as np, onnxruntime as ort, kaldi_native_fbank as knf
import ear
from count import load, norm, wrong, gain
class Judge:
    def __init__(s, path):
        o = ort.SessionOptions(); o.intra_op_num_threads = 1; s.m = ort.InferenceSession(str(path), o); s.i = s.m.get_inputs()[0].name; s.known = {}
    def voice(s, path):
        if path not in s.known:
            o = knf.FbankOptions(); o.frame_opts.dither = 0; o.frame_opts.samp_freq = 16000; o.mel_opts.num_bins = 80; f = knf.OnlineFbank(o); f.accept_waveform(16000, ear.sound(path).tolist()); f.input_finished()
            a = np.stack([f.get_frame(i) for i in range(f.num_frames_ready)]).astype("f4"); a -= a.mean(0); v = s.m.run(None, {s.i: a[None]})[0][0]; s.known[path] = v / np.linalg.norm(v)
        return s.known[path]
if __name__ == "__main__":
    J = [Judge(p) for p in sorted(Path(sys.argv[1]).glob("*.onnx"))]; S = {d: [c for c in load(d) if c.suite.startswith("H-Quiet")] for d in sys.argv[2:]}; every = [c for C in S.values() for c in C]
    def one(c): c.like = [float(j.voice(c.path) @ j.voice(c.voice)) for j in J]
    with ThreadPoolExecutor(3) as ex: list(ex.map(one, every))
    sure = [c for c in every if not c.owner.startswith("cv-")]; line = [float(np.percentile([c.like[k] for c in sure], .5)) for k in range(len(J))]; print("sure labels", len(sure), "takes, line", np.round(line, 2), "middle", np.round(np.median([c.like for c in sure], 0), 2))
    for d, C in S.items():
        for g in ("H-Quiet-RU", "H-Quiet-EN"):
            K = [c for c in C if c.suite == g]
            if not K: continue
            other = [c for c in K if all(a < b for a, b in zip(c.like, line))]; names = sorted({c.owner for c in other}); print("\n" + d, g, len(K), "takes, by another person:", len(other), "from", len(names), "accounts; empty with the lock on:", sum(not norm(c.say["on"]) for c in K), "of them by another person", sum(not norm(c.say["on"]) for c in other))
            if K[0].say["off"] is None: continue
            for n, G in (("all", K), ("without those takes", [c for c in K if c not in other])):
                off, on = [c.say["off"] for c in G], [c.say["on"] for c in G]; print(f"  {n:22} {len(G)} takes, off %.2f on %.2f, empty %d and %d, price %+.2f [%+.2f, %+.2f]" % (*(100 * sum(wrong(c, t) for c, t in zip(G, T)) / sum(len(c.ref) for c in G) for T in (off, on)), *(sum(not norm(t) for t in T) for T in (off, on)), *gain(G, off, on, [g])))
            for c in K:
                if not norm(c.say["on"]) or c in other: print("   ", c.id, c.owner[:9], "ours %.2f," % c.say["whole"], "theirs", np.round(c.like, 2), "another person" if c in other else "same person", "empty" if not norm(c.say["on"]) else f"{wrong(c, c.say['on'])} wrong of {len(c.ref)}")
