#!/usr/bin/env python3
"""Print the wait after key-up from OpenRamble's own journal.

The journal holds timings and never dictated words. Each finished take is one
`dictationCompleted` line with a `recognition` object. `readMilliseconds` is the
time from key-up until the target app read the pasted text, `engineMilliseconds`
is the engine's share of it, and `streamedSegments` counts the pieces that were
recognized while the person was still speaking.

    python3 research/voice-2026-11/journal_wait.py
    python3 research/voice-2026-11/journal_wait.py /path/to/SupportLogs
"""

import glob
import json
import os
import sys

DEFAULT = os.path.expanduser("~/Library/Application Support/OpenRamble/SupportLogs")
BUCKETS = [(0, 10, "Under 10 s"), (10, 30, "10 to 30 s"), (30, 90, "30 to 90 s"),
           (90, None, "90 s and longer"), (0, None, "All takes")]


def percentile(values, share):
    ordered = sorted(values)
    if not ordered:
        return None
    return ordered[min(len(ordered) - 1, int(round(share * (len(ordered) - 1))))]


def takes(folder):
    for path in sorted(glob.glob(os.path.join(folder, "events-*.jsonl"))):
        with open(path, encoding="utf-8") as lines:
            for line in lines:
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                recognition = event.get("recognition")
                if event.get("event") == "dictationCompleted" and isinstance(recognition, dict):
                    yield recognition


def main():
    folder = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
    rows = [r for r in takes(folder) if "readMilliseconds" in r and "audioMilliseconds" in r]
    if not rows:
        sys.exit(f"no finished takes with timings in {folder}")
    print("| Take length | Takes | Key-up until the app has the words, median | 95th percentile | Engine share, median |")
    print("|---|---:|---:|---:|---:|")
    for low, high, name in BUCKETS:
        part = [r for r in rows
                if r["audioMilliseconds"] >= low * 1000
                and (high is None or r["audioMilliseconds"] < high * 1000)]
        if not part:
            continue
        read = [r["readMilliseconds"] for r in part]
        engine = [r["engineMilliseconds"] for r in part if "engineMilliseconds" in r]
        print(f"| {name} | {len(part)} | {percentile(read, 0.5)} ms | {percentile(read, 0.95)} ms "
              f"| {percentile(engine, 0.5)} ms |")
    late = sum(1 for r in rows if r.get("streamedSegments", 0) == 0)
    print(f"\n{late} of {len(rows)} takes were recognized only after key-up.")


if __name__ == "__main__":
    main()
