# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "scipy"]
# ///
"""Compares Swift's Mark.best/Mark.find (test_headless --mark) against played/echo.py's exact math on the same made-up sounds.

  uv run compare_mark.py --swift /path/to/test_headless
  python3 compare_mark.py [--swift /path/to/test_headless]

When scipy is installed, uses scipy.signal (chirp, fftconvolve, resample_poly) identically to played/echo.py.
When scipy is absent offline, falls back to exact numpy math and notes that clearly in its output.
"""
import argparse, json, os, shutil, struct, subprocess, sys
from pathlib import Path

import numpy as np

try:
    from scipy.signal import chirp, fftconvolve, resample_poly
    HAS_SCIPY = True
except ImportError:
    HAS_SCIPY = False

SR = 16_000
THRESHOLD = 0.25


def make_tone(sr=SR):
    n = int(0.5 * sr)
    t = np.arange(n) / sr
    if HAS_SCIPY:
        c = chirp(t, 700, 0.5, 4500, method="logarithmic")
    else:
        beta = 0.5 / np.log(4500.0 / 700.0)
        c = np.cos(2 * np.pi * 700.0 * beta * ((4500.0 / 700.0) ** (t / 0.5) - 1.0))
    return (c * np.hanning(n) ** 0.25).astype(np.float64)


TONE_16 = make_tone(SR)


def conv_full(a, b):
    if HAS_SCIPY:
        return fftconvolve(a, b, mode="full")
    n = len(a) + len(b) - 1
    size = 1 << (n - 1).bit_length()
    return np.fft.irfft(np.fft.rfft(a, size) * np.fft.rfft(b, size), size)[:n]


def conv_valid(a, b):
    if HAS_SCIPY:
        return fftconvolve(a, b, mode="valid")
    full = conv_full(a, b)
    return full[len(b) - 1 : len(a)]


def rms(x):
    return float(np.sqrt(np.mean(x ** 2) + 1e-20))


def echo_ratio(x16):
    """Exact ratio() from played/echo.py."""
    a = np.abs(conv_valid(x16, TONE_16[::-1]))
    e = np.cumsum(np.r_[0.0, x16 ** 2])
    q = a / (np.linalg.norm(TONE_16) * np.sqrt(np.maximum(e[8000:] - e[:-8000], 0.0) + 1e-9))
    return float(q.max()), int(q.argmax())


def downsample_to_16k(x, rate):
    if rate == SR:
        return x.astype(np.float64)
    step = rate // SR
    if HAS_SCIPY:
        return resample_poly(x, 1, step).astype(np.float64)
    # Boxcar average fallback when scipy is unavailable offline.
    m = len(x) // step
    return x[: m * step].reshape(m, step).mean(axis=1).astype(np.float64)


def room_ir(rt, drr, sr, rng):
    n = int(rt * 1.3 * sr)
    h = rng.normal(size=n) * 10.0 ** (-3.0 * np.arange(n) / (rt * sr))
    h[: int(0.002 * sr)] = 0.0
    h *= 10.0 ** (-drr / 20.0) / np.linalg.norm(h)
    h[0] = 1.0
    return h


def write_wav_f32(path, samples, rate):
    data = np.asarray(samples, dtype="<f4").tobytes()
    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF", 36 + len(data), b"WAVE", b"fmt ", 16, 3, 1, rate, rate * 4, 4, 32, b"data", len(data),
    )
    path.write_bytes(header + data)


def build_cases(work_dir):
    rng = np.random.default_rng(5)
    cases = []

    def add(name, rate, x, expect_at):
        p = work_dir / f"{name}.wav"
        write_wav_f32(p, x, rate)
        cases.append((name, rate, p, x.astype(np.float64), expect_at))

    # 1. Clean 16 kHz tone
    x = np.zeros(2 * SR)
    at = int(0.65 * SR)
    x[at : at + len(TONE_16)] = TONE_16 * 0.35
    add("clean_16k", SR, x, 0.65)

    # 2. Clean 48 kHz tone
    sr48 = 48_000
    tone48 = make_tone(sr48)
    x = np.zeros(2 * sr48)
    at48 = int(0.70 * sr48)
    x[at48 : at48 + len(tone48)] = tone48 * 0.35
    add("clean_48k", sr48, x, 0.70)

    # 3. Echo + noise 16 kHz (rt=0.30, drr=0, snr=20)
    x = np.zeros(2 * SR)
    at = int(0.55 * SR)
    y = conv_full(TONE_16, room_ir(0.30, 0, SR, rng))
    m = min(len(y), len(x) - at)
    x[at : at + m] = y[:m]
    x = x + rng.normal(size=len(x)) * rms(TONE_16) * 10.0 ** (-20 / 20)
    x *= 0.3 / max(np.max(np.abs(x)), 1e-6)
    add("echo_rt030_drr0_snr20_16k", SR, x, 0.55)

    # 4. Echo + noise 48 kHz (rt=0.45, drr=0, snr=20)
    x = np.zeros(2 * sr48)
    at48 = int(0.42 * sr48)
    y = conv_full(tone48, room_ir(0.45, 0, sr48, rng))
    m = min(len(y), len(x) - at48)
    x[at48 : at48 + m] = y[:m]
    x = x + rng.normal(size=len(x)) * rms(tone48) * 10.0 ** (-20 / 20)
    x *= 0.3 / max(np.max(np.abs(x)), 1e-6)
    add("echo_rt045_drr0_snr20_48k", sr48, x, 0.42)

    # 5. Harsh echo + noise 16 kHz (rt=0.80, drr=-6, snr=10, hardest cell in echo.py)
    x = np.zeros(2 * SR)
    at = int(0.80 * SR)
    y = conv_full(TONE_16, room_ir(0.80, -6, SR, rng))
    m = min(len(y), len(x) - at)
    x[at : at + m] = y[:m]
    x = x + rng.normal(size=len(x)) * rms(TONE_16) * 10.0 ** (-10 / 20)
    x *= 0.3 / max(np.max(np.abs(x)), 1e-6)
    add("echo_rt080_drr-6_snr10_16k", SR, x, 0.80)

    # 6. Pure noise 48 kHz (no tone)
    add("noise_only_48k", sr48, rng.normal(size=2 * sr48) * 0.1, None)

    # 7. Pure sines 48 kHz (no tone)
    t48 = np.arange(2 * sr48) / sr48
    add("sine_only_48k", sr48, 0.15 * np.sin(2 * np.pi * 1000 * t48) + 0.1 * np.sin(2 * np.pi * 2300 * t48), None)

    # 8. Pulsed speech-like harmonics + noise 48 kHz (no tone)
    env = 0.5 * (1.0 + np.sin(2 * np.pi * 4.0 * t48))
    speech = env * (0.12 * np.sin(2 * np.pi * 180 * t48) + 0.08 * np.sin(2 * np.pi * 540 * t48) + 0.05 * np.sin(2 * np.pi * 1400 * t48))
    add("speech_like_48k", sr48, speech + rng.normal(size=2 * sr48) * 0.02, None)

    return cases


def check_plan(plan_path):
    P = json.loads(plan_path.read_text())
    assert len(P["blocks"]) == 12, len(P["blocks"])
    assert P["setup"] + P["block"] == 178.0, P["setup"] + P["block"]
    assert P["slots"] == 8 and P["slot"] == 10.0
    total_sentences = sum(len(b["sentences"]) for b in P["blocks"])
    assert total_sentences == 48, total_sentences
    for b in P["blocks"]:
        assert b["sample"] <= P["sampleMost"], (b["who"], b["sample"])
        for s in b["sentences"]:
            assert P["speech"] + s["seconds"] + 0.3 <= P["slot"] - 0.2, (s["id"], s["seconds"])
    print(f"plan.json OK: {len(P['blocks'])} people, {total_sentences} sentences, setup+block={P['setup'] + P['block']:.1f}s")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--swift", help="Path to compiled test_headless binary")
    parser.add_argument("--plan", default=str(Path(__file__).resolve().parent / "played/plan.json"))
    args = parser.parse_args()

    print("backend:", "scipy (exact played/echo.py)" if HAS_SCIPY else "numpy fallback (scipy not installed locally)")
    check_plan(Path(args.plan))

    work_dir = Path.cwd() / f".compare-mark-{os.getpid()}"
    if work_dir.exists():
        shutil.rmtree(work_dir)
    work_dir.mkdir(parents=True)
    try:
        cases = build_cases(work_dir)
        echo_results = []
        for name, rate, path, x, expect_at in cases:
            # Round-trip through float32 so Python and Swift see the exact same samples.
            x32 = x.astype(np.float32).astype(np.float64)
            q, place = echo_ratio(downsample_to_16k(x32, rate))
            echo_results.append((name, rate, path, expect_at, place / SR, q))

        swift_by_file = None
        if args.swift:
            cmd = [args.swift, "--mark", *[str(p) for _, _, p, _, _ in cases]]
            out = subprocess.check_output(cmd, text=True)
            swift_by_file = {row["file"]: row for row in json.loads(out)}

        print(f"{'case':28} {'expect':>7} {'echo_at':>8} {'echo_q':>7} {'swift_at':>8} {'swift_q':>8} {'d_ms':>7} {'d_q':>8}")
        for name, rate, path, expect_at, e_at, e_q in echo_results:
            exp_s = f"{expect_at:.2f}s" if expect_at is not None else "none"
            if expect_at is not None:
                assert e_q > THRESHOLD, f"{name}: echo.py alike {e_q:.4f} <= {THRESHOLD}"
                assert abs(e_at - expect_at) < 0.002, f"{name}: echo.py at {e_at:.4f} != {expect_at}"
            else:
                assert e_q < THRESHOLD, f"{name}: echo.py false positive {e_q:.4f}"

            if swift_by_file is not None:
                sw = swift_by_file[str(path)]
                s_at, s_q, s_found = sw["at"], sw["alike"], sw["found"]
                d_ms = (s_at - e_at) * 1000.0
                d_q = s_q - e_q
                print(f"{name:28} {exp_s:>7} {e_at:8.4f} {e_q:7.4f} {s_at:8.4f} {s_q:8.4f} {d_ms:+7.2f} {d_q:+8.5f}")
                if expect_at is not None:
                    assert s_found and s_q > THRESHOLD, f"{name}: Swift missed tone ({s_q})"
                    assert abs(s_at - expect_at) < 0.002, f"{name}: Swift at {s_at:.4f} != {expect_at}"
                    assert abs(s_at - e_at) < 0.002, f"{name}: Swift vs echo.py position diff {d_ms:+.2f} ms"
                    if rate == SR:
                        assert abs(d_q) < 1e-4, f"{name}: 16 kHz alike diff {d_q}"
                    else:
                        assert abs(d_q) < 0.08, f"{name}: 48 kHz alike diff {d_q}"
                else:
                    assert not s_found and s_q < THRESHOLD, f"{name}: Swift false positive ({s_q})"
            else:
                print(f"{name:28} {exp_s:>7} {e_at:8.4f} {e_q:7.4f} {'(n/a)':>8} {'(n/a)':>8} {'(n/a)':>7} {'(n/a)':>8}")

        if swift_by_file is None:
            print("Python reference checks passed (Swift comparison skipped: pass --swift /path/to/test_headless)")
        else:
            print("ALL SWIFT VS ECHO.PY COMPARISONS PASSED")
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
