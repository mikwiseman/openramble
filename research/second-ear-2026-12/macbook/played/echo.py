# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy"]
# ///
"""For the limit in Played.swift (Mark.threshold, now 600): how far the tone stands over the middle of the correlation in rooms with different echo and noise,
and how far everything else gets without the tone. The limit belongs between the two. Never run yet.

  uv run echo.py [voices.wav noise.wav plan.json]
"""
import json, sys, numpy as np
from scipy.io import wavfile
from scipy.signal import chirp, fftconvolve, resample_poly
SR, rng = 16000, np.random.default_rng(5)
t = np.arange(8000) / SR; tone = chirp(t, 700, .5, 4500, method="logarithmic") * np.hanning(8000) ** .25
def rms(x): return np.sqrt(np.mean(x ** 2) + 1e-20)
def ratio(x):
    a = np.abs(fftconvolve(x, tone[::-1], "valid")); return a.max() / np.sort(a[::7])[len(a[::7]) // 2], int(a.argmax())
def room(rt, drr):
    n = int(rt * 1.3 * SR); h = rng.normal(size=n) * 10 ** (-3 * np.arange(n) / (rt * SR)); h[: int(.002 * SR)] = 0; h *= 10 ** (-drr / 20) / np.linalg.norm(h); h[0] = 1; return h
def read(p): r, x = wavfile.read(p); x = x / 32768 if x.dtype == np.int16 else x; return resample_poly(x if x.ndim == 1 else x[:, 0], 1, r // SR).astype(float)
print("lowest of 40 places in the two seconds; rows: echo, columns: tone over the room's noise in dB")
for rt in (.2, .3, .45, .6, .8):
    for drr in (6, 0, -6):
        row = []
        for snr in (40, 30, 20, 10):
            got = []
            for _ in range(40):
                x = np.zeros(2 * SR); at = int(rng.integers(0, 2 * SR - 8000)); y = fftconvolve(tone, room(rt, drr)); m = min(len(y), 2 * SR - at); x[at : at + m] = y[:m]
                q, place = ratio(x + rng.normal(size=2 * SR) * rms(tone) * 10 ** (-snr / 20)); got.append(q if abs(place - at) < 32 else 0)
            row.append(min(got))
        print(f"echo {rt:.2f} s, direct {drr:+d} dB:", " ".join(f"{v:7.0f}" for v in row))
if len(sys.argv) > 3:
    v, n, P = read(sys.argv[1]), read(sys.argv[2]), json.load(open(sys.argv[3])); marks = [P["setup"] + b * P["block"] + P["mark"] for b in range(len(P["blocks"]))]
    for name, x in (("voices alone", v), ("noise alone", n), ("both", v + .5 * n)):
        x = fftconvolve(x, room(.45, 0))[: len(x)]; q = [ratio(x[i : i + 2 * SR])[0] for i in range(0, len(x) - 2 * SR, SR) if all(not (m - 2.1 < i / SR < m + .6) for m in marks) and rms(x[i : i + 2 * SR]) > 1e-5]
        print(f"{name}: without the tone at most {max(q):.0f}, 99 of 100 under {np.percentile(q, 99):.0f}, {len(q)} windows")
