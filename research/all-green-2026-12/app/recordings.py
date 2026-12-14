"""Prepare the frozen, local two-speaker replay. No audio leaves the run directory."""
import hashlib
import json
import wave
from collections import defaultdict
from pathlib import Path

import numpy as np

RATE = 16000
LENGTHS = (0.5, 1, 2, 4, 8)
LEVELS = (0, -6, -12, -20)
# A speaks before and after B. C is always absent. Each person appears in one group only.
GROUPS = ("eee", "eee", "ere", "ree", "rre", "ree")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_wav(path):
    with wave.open(str(path), "rb") as wav:
        if (wav.getframerate(), wav.getnchannels(), wav.getsampwidth()) != (RATE, 1, 2):
            raise ValueError("expected 16 kHz mono PCM16")
        samples = np.frombuffer(wav.readframes(wav.getnframes()), dtype="<i2")
        if len(samples) != wav.getnframes() or not np.any(samples):
            raise ValueError("empty or incomplete recording")
        return samples.astype(np.float32) / 32768


def groups(board, *, condition="background_speech", exclude=()):
    if condition not in ("background_speech", "clean"):
        raise ValueError("unexpected source condition")
    inputs = json.loads((board / "inputs.json").read_bytes())
    people = defaultdict(list)
    for lang in ("en", "ru"):
        for row in inputs[f"{lang}_{condition}_test"]:
            if row["condition"] != condition or row["language"] != lang:
                raise ValueError("unexpected source condition")
            if row["speaker"] not in exclude:
                people[row["speaker"]].append(row)
    available = {"e": [], "r": []}
    for speaker, rows in sorted(people.items()):
        languages = {r["language"] for r in rows}
        if len(languages) == 1:  # Exclude an ID shared between the two languages.
            available[languages.pop()[0]].append(sorted(rows, key=lambda x: x["id"]))

    # Reserve one long unbroken interruption per group before assigning the other roles.
    selected = {}
    for slot in (1, 0, 2):
        for index, pattern in enumerate(GROUPS):
            pool = available[pattern[slot]]
            position = next((i for i, rows in enumerate(pool)
                             if (slot != 1 or max(x["seconds"] for x in rows) >= 8)
                             and (condition != "clean" or
                                  sum(2.4 <= x["seconds"] <= 5.5 for x in rows) >= 2 - slot)), None)
            if position is None:
                raise ValueError("not enough distinct speakers or long interruptions")
            selected[index, slot] = pool.pop(position)
    for index in range(len(GROUPS)):
        yield [selected[index, slot] for slot in range(3)]


def quiet_start(switch, first_samples):
    """Attenuate a copy of the final 16 kHz Float32 mix through the first speech onset."""
    blocks = switch[:first_samples // 320 * 320].reshape(-1, 320)
    if len(blocks) < 5:
        raise ValueError("quiet-start first turn is too short")
    energy = np.square(blocks, dtype=np.float64).mean(axis=1)
    active = energy > max(1e-8, energy.max() * .01)
    windows = np.lib.stride_tricks.sliding_window_view(active, 5)
    starts = np.flatnonzero(windows.sum(axis=1) >= 4)
    if not starts.size:
        raise ValueError("quiet-start requires a sustained speech onset")
    s = int(starts[0]) * 320
    if s + 8000 > first_samples:
        raise ValueError("quiet-start requires 500 ms from onset in the first turn")
    quiet = switch.copy()
    quiet[:s + 4800] *= np.float32(.04)
    quiet[s + 4800:s + 8000] *= np.linspace(.04, 1, 3200, dtype="<f4")
    return quiet


def prepare(board, root, suite, *, clean_excluding=None):
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    plan = {"enroll": {}, "takes": []}
    truth, hashes = {}, {}
    enrollment, testing = set(), set()

    def save(name, pcm):
        raw = np.asarray(pcm, dtype="<f4").tobytes()
        (root / (name + ".f32")).write_bytes(raw)
        hashes[name] = digest(raw)

    def read(row, training=False):
        for key in ("locale", "id"):
            if not row[key] or Path(row[key]).name != row[key] or row[key] in {".", ".."}:
                raise ValueError("invalid source identifier")
        path = board / "audio" / row["locale"] / row["condition"] / (row["id"] + ".wav")
        pcm = read_wav(path)
        (enrollment if training else testing).add(digest(pcm.tobytes()))
        return pcm

    cohorts = (groups(board) if clean_excluding is None else
               groups(board, condition="clean", exclude=clean_excluding))
    for group, people in enumerate(cohorts):
        a, b, c = names = [f"g{group}{role}" for role in "abc"]
        speakers = {name: rows[0]["speaker"] for name, rows in zip(names, people)}
        languages = {name: rows[0]["language"] for name, rows in zip(names, people)}
        one, two = [r for r in people[0] if 2.4 <= r["seconds"] <= 5.5][:2]
        middle = next(r for r in people[1] if 2.4 <= r["seconds"] <= 5.5)
        long = next(r for r in people[1] if r["seconds"] >= 8)
        reserved = [one, two, middle, long]
        for name, rows in zip(names, people):
            clips = [r for r in rows if r not in reserved and 3 <= r["seconds"] <= 9
                     and all(r["reference"] != x["reference"] for x in reserved)]
            plan["enroll"][name] = []
            for j, r in enumerate(clips[:40]):
                key = f"{name}-{j}"
                save(key, read(r, training=True))
                plan["enroll"][name].append(key)

        left, right, center, extended = [read(row) for row in reserved]

        def record(kind, audio, profiles, turns, level=0, length=None):
            key = f"take-{len(truth):03d}"
            save(key, audio)
            plan["takes"].append(dict(id=key, profiles=profiles))
            truth[key] = dict(group=group, kind=kind, owner=profiles[0], turns=turns,
                              speakers=speakers, languages=languages, seconds=length, db=level)

        def take(kind, parts, profiles, gap=0.6, level=0, length=None):
            parts_pcm, turns = [], []
            offset = 0
            for voice, pcm, row in parts:
                if offset:
                    silence = np.zeros(round(RATE * gap), dtype=np.float32)
                    parts_pcm.append(silence)
                    offset += len(silence)
                # Equalize clip RMS, then set the bystander's relative level. A common
                # peak ceiling below preserves all relative gains, including the tail.
                rms = np.sqrt(np.mean(np.square(pcm, dtype=np.float64)))
                if not rms:
                    raise ValueError("silent source window")
                gain = 10 ** ((-26 + (level if voice == b else 0)) / 20) / rms
                parts_pcm.append(pcm * gain)
                turns.append(dict(voice=voice, start=offset / RATE, end=(offset + len(pcm)) / RATE,
                                  source=row["id"], reference=row["reference"] if row is not long else None))
                offset += len(pcm)
            audio = np.concatenate(parts_pcm)
            audio = np.asarray(audio / max(1, np.max(np.abs(audio)) / 0.95), dtype="<f4")
            record(kind, audio, profiles, turns, level, length)
            return audio, turns

        first, last, other = (a, left, one), (a, right, two), (b, center, middle)
        switch, switch_turns = take("switch", [first, other, last], names)
        if suite == "switch":
            continue
        take("no-gap", [first, other, last], [a], gap=0)
        take("after", [first, other], [a])
        take("absent", [other], [a])
        take("owner", [first, last], [a])
        take("repeat", [first, first], [a])
        if suite == "full" and clean_excluding is not None:
            record("quiet-start", quiet_start(switch, len(left)), [a], switch_turns)
        else:
            quiet = left.copy()
            quiet[:RATE // 2] *= 0.04
            take("quiet-start", [(a, quiet, one), other, last], [a])
        take("thinking", [first, (b, extended, long), last], [a], gap=4, level=-12)
        if clean_excluding is not None:
            # Match switch audio exactly apart from the two gaps.
            take("wide-gap", [first, other, last], [a], gap=4)
        for i, length in enumerate(LENGTHS):
            count = round(RATE * length)
            start = (len(extended) - count) // 2
            if start < 0:
                raise ValueError("cannot fill interruption")
            excerpt = (b, extended[start:start + count], long)
            # Balance each duration across all levels in the short run.
            levels = LEVELS if suite == "full" else [LEVELS[(group + i) % len(LEVELS)]]
            for db in levels:
                take("pause", [first, excerpt, last], [a], level=db, length=length)

    if enrollment & testing:
        raise ValueError("enrollment audio leaked into evaluation")
    for filename, obj in (("plan", plan), ("truth", truth), ("hashes", hashes)):
        (root / (filename + ".json")).write_text(json.dumps(obj, sort_keys=True))
    return len(truth)
