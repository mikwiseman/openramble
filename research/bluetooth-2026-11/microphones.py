"""How fast each kind of microphone starts, and how much audio it loses.

    python3 -I microphones.py                 this Mac's journal
    python3 -I microphones.py events.jsonl    the journal of a saved Error Report

One row per kind of microphone and device rate, from the `dictationCompleted`
lines of the support journal. "Start" is `microphoneStartupMilliseconds`: the
capture accepting the start, until its first 16 kHz frame. "Lost" is
`lostAudioMilliseconds`: audio the device produced that the capture never
received. p50 and p95 interpolate between takes. Takes from a build that did
not record the kind yet are the row "not recorded".

A take that never completed has no row. The lines under the table count those
that ended because of the microphone, whatever kind it was: lost or changed
during the take, or not started within 5 s of the key-down, or not started
when a key held for 1.5 s or longer was released.
"""
import glob
import json
import os
import sys

JOURNAL = "~/Library/Application Support/OpenRamble/SupportLogs/events-*.jsonl"
KINDS = ["builtIn", "bluetooth", "usb", "other", None]
NAMES = {"builtIn": "Built-in", "bluetooth": "Bluetooth", "usb": "USB", "other": "Other", None: "not recorded"}


def percentile(values, p):
    values = sorted(values)
    rank = p * (len(values) - 1)
    low, high = int(rank), min(int(rank) + 1, len(values) - 1)
    return values[low] + (values[high] - values[low]) * (rank - low)


def spread(values):
    values = [v for v in values if v is not None]
    if not values:
        return "n/a"
    return f"{percentile(values, 0.5):.0f} / {percentile(values, 0.95):.0f} / {max(values):.0f}"


paths = sys.argv[1:] or sorted(glob.glob(os.path.expanduser(JOURNAL)))
if not paths:
    sys.exit("No journal found. Pass the path of an events.jsonl.")

takes, lost_microphone, slow_start = {}, 0, 0
for path in paths:
    with open(path, encoding="utf-8") as lines:
        for line in lines:
            try:
                entry = json.loads(line)
            except ValueError:
                continue  # a line cut short by a crash
            event = entry.get("event")
            if event == "audioConfigurationChanged":
                lost_microphone += 1
            elif event == "dictationFailed" and entry.get("failureReason") == "microphoneStartTimedOut":
                slow_start += 1
            elif event == "dictationCompleted" and entry.get("recognition"):
                take = entry["recognition"]
                key = (take.get("microphoneKind"), take.get("microphoneSampleRate"))
                takes.setdefault(key, []).append(take)

print("| Microphone | Rate, Hz | Takes | Start p50 / p95 / max, ms | Lost p50 / p95 / max, ms | Takes that lost audio |")
print("|---|---:|---:|---:|---:|---:|")
for kind, rate in sorted(takes, key=lambda key: (KINDS.index(key[0]) if key[0] in KINDS else len(KINDS), key[1] or 0)):
    group = takes[(kind, rate)]
    lost = [take.get("lostAudioMilliseconds") for take in group]
    print(f"| {NAMES.get(kind, kind)} | {rate or 'n/a'} | {len(group)} "
          f"| {spread([take.get('microphoneStartupMilliseconds') for take in group])} "
          f"| {spread(lost)} | {sum(1 for value in lost if value)} |")

print()
print(f"Takes ended because the microphone was lost or changed: {lost_microphone}")
print(f"Takes ended because the microphone did not start in time: {slow_start}")
