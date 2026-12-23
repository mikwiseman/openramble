#!/usr/bin/env python3
"""Hold a take back when the sound is clear and no part of it resembles the owner.  rule.py SET_DIR [SET_DIR ...] [--rule T R] [--both]
best    the owner's likeness in the three nearest 80 ms steps of the 1.6 s window (feature 2 of the four the lock already gets)
spread  loud minus soft, 95th minus 10th percentile of the step levels in dB (feature 3). A crowd or music fills the gaps and makes it small.
band    how much of the sound lies above 5 kHz (band.py). Under -55 dB it is a phone-quality call, where the owner's likeness falls too.
Hold if spread >= R and best < T and band >= -55. Nothing is read twice.
--both  the second form: best must be under T in the 0.64 s window too (feature 1), so that one word of the owner keeps the take."""
import sys
from count import *
import ear
from band import band
def best(f, both=False): return max(float(np.sort(f[:, k])[-3:].mean()) for k in ((0, 1) if both else (1,)))
def spread(f): e = 20 * f[:, 2]; return float(np.percentile(e, 95) - np.percentile(e, 10))
if __name__ == "__main__":
    a = sys.argv[1:]; rule = None; both = "--both" in a; a = [x for x in a if x != "--both"]
    if "--rule" in a: i = a.index("--rule"); rule = float(a[i + 1]), float(a[i + 2]); a = a[:i]
    S = {d.rstrip("/").split("/")[-1]: load(d) for d in a}
    for C in S.values():
        for c in C: f = c.near[: min(len(c.near), len(c.speech))]; c.b, c.r, c.w = best(f, both), spread(f), bool(norm(c.say["on"])); c.wide = band(ear.sound(c.path)) >= -55
    if rule is None:
        print("spread  best | owner takes held, of those with words | written strangers held")
        for R in (18, 20, 22, 25):
            for T in (.17, .20, .22, .25, .28, .30, .34, .38):
                h = lambda c: c.w and c.wide and c.r >= R and c.b < T; out = f"{R:5} {T:6.2f} |"; o = l = 0
                for s, C in S.items():
                    own = [c for c in C if c.suite in ROWS and c.w]; k = sum(map(h, own)); o += k; l += len(own); out += f" {s} {k}/{len(own)}"
                out += f" = {100 * o / l:.2f}% |"
                for s, C in S.items():
                    for g in ("RU", "EN"):
                        x = [c for c in C if c.suite in ALONE and c.suite.endswith(g) and c.w]
                        if x: out += f" {s}-{g} {sum(map(h, x))}/{len(x)}"
                print(out)
    else:
        T, R = rule
        for s, C in S.items():
            h = lambda c: c.w and c.wide and c.r >= R and c.b < T; new = ["" if h(c) else c.say["on"] for c in C]; on = [c.say["on"] for c in C]
            print("set", s); table(C, {"lock today": on, f"with the rule {T} {R:g}{' both' if both else ''}": new})
            for k in [k for k in ROWS + ALONE if any(c.suite == k for c in C)]: print(f"  {k:20} change %+.2f [%+.2f, %+.2f]" % gain(C, on, new, [k]))
            own = [c for c in C if c.suite in ROWS and c.w]; print(f"  owner takes held {sum(map(h, own))} of {len(own)}:"); [print("   ", c.id, f"best {c.b:.2f} spread {c.r:.0f} {c.seconds:.1f} s, {len(c.ref)} words, {wrong(c, c.say['on'])} wrong today") for c in own if h(c)]
