#!/usr/bin/env python3
"""how_takes_end.py FOLDER [--voice MS_PER_S] [--helper MS_PER_S]

What it would save on real dictations if a helper listened early. Every recording
ends where the key went up, so the quiet at its end is the time the person let
pass, and the pauses in it are the ones the app saw.

  after the key   the whole take, up to 30 seconds; what the app does
  in the pauses   the whole take so far in every pause, up to 30 seconds. It counts
                  only if nothing was said after the pause. Tried and dropped.
  long takes      as after the key, and beyond 30 seconds every finished piece
                  while the person speaks, the last one after the key

Reads every 16 kHz WAV under FOLDER, runs the app's own cutting rule over it
(SpeechSegmenter.swift: a look after 0.35 s of quiet, a cut after 0.7 s once 15 s
are pending) and prints counts and times. Nothing is transcribed, written or sent,
and no file name is printed. The times come from the two speeds, measured on an M4
Pro: 5 ms for Voice 5.1 and 11 ms for the helper for each second of sound, and
15 ms for any reading at all. It takes the loudness rule for "quiet"; in a loud
room the app asks its speech detector instead, so there it sees more pauses.
"""
import argparse
import array
import sys
import wave
from pathlib import Path

# The app looks at the sound in blocks of 90 ms (CaptureBlock).
RATE, STEP, LOUD = 16_000, 1_440, int(0.02 * 32_768)
LOOK, CUT, RELAXED, PENDING, SHORTEST = (int(s * RATE) for s in (0.35, 0.7, 0.35, 15, 2))
RELAX_AFTER, LONGEST, PAD = 30 * RATE, 30 * RATE, int(0.4 * RATE)


def peaks(path):
    with wave.open(str(path)) as f:
        if f.getframerate() != RATE or f.getsampwidth() != 2:
            return None
        channels, pcm = f.getnchannels(), array.array("h", f.readframes(f.getnframes()))
    pcm = pcm[::channels]
    return len(pcm), [max(max(part), -min(part)) for part in (pcm[i : i + STEP] for i in range(0, len(pcm), STEP))]


def follow(total, loud):
    """The looks and the cuts, each as (from, to, seen at) in samples of the take, and the look of
    the pause the take ends in, if there is one. A cut may lie inside that pause, after its look."""
    base = at = quiet = 0
    heard, looked, final, looks, cuts = False, False, None, [], []
    for peak in loud:
        at = min(at + STEP, total)
        if peak >= LOUD:
            heard, looked, quiet, final = True, False, 0, None
            continue
        if not heard:
            continue
        quiet += STEP
        pending = at - base
        if pending >= PENDING and quiet >= (RELAXED if pending >= RELAX_AFTER else CUT):
            cut = at - quiet // 2
            cuts.append((base, cut, at))
            base, quiet, heard, looked = cut, quiet - quiet // 2, False, False
        elif not looked and quiet >= LOOK and pending - quiet + min(quiet, PAD) >= SHORTEST:
            looked, final = True, (base, at - quiet + min(quiet, PAD), at)
            looks.append(final)
    return base, cuts, looks, final


def main():
    ask = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ask.add_argument("folder", type=Path)
    ask.add_argument("--voice", type=float, default=5)
    ask.add_argument("--helper", type=float, default=11)
    a = ask.parse_args()
    voice = lambda n: 0.015 + a.voice * n / RATE / 1000
    helper = lambda n: 0.015 + a.helper * n / RATE / 1000
    rows, other = [], 0
    for path in a.folder.rglob("*.wav"):
        try:
            got = peaks(path)
        except (wave.Error, EOFError, OSError):
            got = None
        if not got or got[0] < RATE:
            other += 1
            continue
        total, loud = got
        base, cuts, looks, final = follow(total, loud)
        key, short = total / RATE, total <= LONGEST
        # When the app's own model has the end, and when it had the last pause.
        read_at = final[2] / RATE + voice(final[1] - final[0]) if final else key + voice(total - base)
        ready = max(key, read_at)
        # Beyond 30 seconds nobody asks the helper today.
        after = ready + helper(total) if short else ready
        in_pauses = max(ready, read_at + helper(final[1])) if short and final else after
        # A piece that is cut late may still be on its way when the end's turn comes.
        ends_in_cut = bool(final and cuts and cuts[-1][2] > final[2])
        left = 0 if ends_in_cut else (final[1] if final else total) - base
        free, parts = LONGEST / RATE, 0
        for start, end, at in cuts:
            if end - start <= LONGEST:
                free = max(free, at / RATE + voice(end - start)) + helper(end - start)
                parts += end - start
        last = max(ready, free) + helper(left) if 0 < left <= LONGEST else max(ready, free)
        in_pieces = after if short else last
        # The sound the helper reads in all, for each way.
        once = total if short else 0
        so_far = sum(end for _, end, _ in looks if end <= LONGEST) + (0 if final else once)
        parts = once if short else parts + left
        waits = [1000 * (t - key) for t in (ready, after, in_pauses, in_pieces)]
        # A pause was read, and the person spoke on after it: that reading was for nothing.
        rows.append((key, "pause" if final else "late" if looks else "none", waits, [n / RATE for n in (once, so_far, parts)]))
    if not rows:
        sys.exit(f"no 16 kHz WAV files of a second or more here ({other} others)")

    def line(name, some):
        if not some:
            return
        print(f"{name:12} {len(some):6}  ", end="")
        for end in ("pause", "late", "none"):
            print(f" {100 * sum(r[1] == end for r in some) / len(some):6.0f}%", end="")
        for k in range(4):
            waits = sorted(r[2][k] for r in some)
            print(f"   {waits[len(waits) // 2]:5.0f} {waits[int(.9 * len(waits))]:5.0f}", end="")
        spoken = sum(r[0] for r in some)
        print("   " + "".join(f"{sum(r[3][k] for r in some) / spoken:5.1f}" for k in range(3)))

    print(f"{len(rows)} recordings, {sum(r[0] for r in rows) / 3600:.1f} hours, {other} files left out")
    print("The wait after the key in ms, middle and slowest tenth; the sound the helper reads, as times the take.")
    print("The key goes up: in a pause that was read; after more words, so that the last pause was read for")
    print("nothing and the helper starts anew; or in a take without a pause that could be read.")
    print(f"{'length':12} {'takes':>6}   {'pause':>7} {'words':>7} {'none':>7}   {'no helper':>11}   {'after key':>11}"
          f"   {'in pauses':>11}   {'long takes':>11}   sound: after, pauses, long")
    for low, high in ((1, 5), (5, 10), (10, 20), (20, 30), (30, 60), (60, 10**9)):
        line(f"{low} to {high} s" if high < 10**9 else f"over {low} s", [r for r in rows if low <= r[0] < high])
    line("all", rows)


if __name__ == "__main__":
    main()
