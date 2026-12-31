#!/usr/bin/env python3
"""Turns the files that people sent into the sound that every app hears.

    python3 -B prepare.py PEOPLE ROUND
    python3 -B prepare.py --rehearsal PEOPLE ROUND     the same with files of a try
    python3 -B prepare.py --forget NUMBER ROUND        somebody took the consent back

PEOPLE is where `voices.py --whispers receive` put them (~/Ramble Whispers) and is
only read. ROUND is a new folder: takes.json, and one sound for each take. The
folder holds people's voices, so it stays on this Mac. Needs numpy.
Prints numbers only, and opens no text of any app.

PEOPLE/left-out.txt names who may never be counted, one a line, with the reason:
    007 works on Ramble
"""
import datetime
import hashlib
import json
import os
import re
import sys
import wave
from pathlib import Path

import numpy as np

from words import read_accepted, words

HERE = Path(__file__).resolve().parent
KINDS = ["aloud", "lesson"] + ["whisper"] * 10 + ["silent"]   # what a complete person has, in the recorder's order
MICROPHONES, RATE = 3, 48_000
LEAST = 4                                                     # RULE.md: so many sentences in the two rooms that decide
MOST, DAYS = 25, 28                                           # RULE.md: then we stop
FIXED = re.compile(r"Ramble's version: *(\d+(?:\.\d+)+).*Date: *\S.*FIXED")


def checksum(name: str) -> str:
    return hashlib.sha256((HERE / name).read_bytes()).hexdigest()


def room_of(take: dict) -> str:
    """The room that was measured, by RULE.md. At 4 dB both rooms fit: then it is the softer one."""
    if take["room"] == "quiet":
        return "quiet"
    under = take["noise"]["under"]
    return "softer" if 4 <= under <= 12 else "as loud" if -4 <= under < 4 else "outside"


def first_microphone(path: Path) -> np.ndarray:
    """The first of three channels, from -1 to 1."""
    with wave.open(str(path)) as file:
        if (file.getnchannels(), file.getsampwidth(), file.getframerate()) != (MICROPHONES, 3, RATE):
            raise ValueError(f"{path.name}: not three microphones of 24 bits and {RATE} Hz")
        frames = np.frombuffer(file.readframes(file.getnframes()), np.uint8)
    low, middle, high = frames.reshape(-1, MICROPHONES, 3)[:, 0].astype(np.int32).T
    return ((low | middle << 8 | high << 16) ^ 0x800000) / 0x800000 - 1


def raised(sound: np.ndarray) -> np.ndarray:
    """As loud as macOS gives one microphone to an app (ThreeMicSettings.raised)."""
    loud = sound * 28
    over = np.abs(loud) - 0.7
    return np.where(over <= 0, loud, np.copysign(0.7 + 0.3 * np.tanh(np.maximum(over, 0) / 0.3), loud))


def write(path: Path, sound: np.ndarray) -> None:
    with wave.open(str(path), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(np.round(sound * 32767).astype("<i2").tobytes())


def day(time: str) -> datetime.datetime:
    return datetime.datetime.strptime(time, "%Y-%m-%dT%H:%M:%SZ")


def people_of(folder: Path, rehearsal: bool) -> tuple:
    """Everybody who sent something and why some don't count, and the day of the first file."""
    out_file = folder / "left-out.txt"
    left_out = dict(line.split(None, 1) for line in out_file.read_text(encoding="utf-8").splitlines() if line.strip()) if out_file.exists() else {}
    people, names = [], set()
    for path in sorted((folder / "people").glob("*.json"), key=lambda one: int(one.stem)):
        number, about = path.stem, json.loads(path.read_text(encoding="utf-8"))
        takes = [json.loads(one.read_text(encoding="utf-8")) for one in (folder / "recordings" / number).glob("*.json")]
        takes.sort(key=lambda take: take["at"])
        why, name = "", ""
        if about.get("left"):
            why = "took the consent back"
        elif bool(about.get("try")) != rehearsal:
            why = "is no try" if rehearsal else "is a try"
        elif number in left_out:
            why = left_out[number].strip()
        elif [(take["at"], take["kind"]) for take in takes] != list(enumerate(KINDS)):
            why = f"not complete, {len(takes)} of {len(KINDS)} takes"
        elif any((take["channels"], take["rate"]) != (MICROPHONES, RATE) for take in takes):
            why = "has a take that isn't from three microphones"
        elif (found := sum(room_of(take) in ("softer", "as loud") for take in takes if take["kind"] == "whisper")) < LEAST:
            why = f"only {found} sentences beside the two voices as loud as they should be"
        else:
            papers = json.loads((folder / "signed" / f"{number}.json").read_text(encoding="utf-8"))
            name = papers[-1]["signed"]["name"].casefold()
            if name in names:
                why = "has the name of somebody who is counted already"
        if not why:
            names.add(name)
        whole = max((take["received"] for take in takes), default=about["since"])
        people.append({"person": number, "set": takes[0]["set"] if takes else "", "since": about["since"], "whole": whole, "why": why, "takes": takes})
    first = min((one["since"] for one in people if one["why"] not in ("is a try", "is no try")), default="")
    fits = sorted((one for one in people if not one["why"]), key=lambda one: (one["whole"], int(one["person"])))
    for place, one in enumerate(fits):
        if day(one["whole"]) - day(first) > datetime.timedelta(days=DAYS):
            one["why"] = f"came more than {DAYS} days after the first file"
        elif place >= MOST:
            one["why"] = f"came after the first {MOST}"
    return people, first


def order(people: list) -> list:
    """Who is heard after whom: those with the same ten sentences as far apart as possible."""
    rest, row = list(people), []
    while rest:
        sets = [one["set"] for one in reversed(row)]
        row.append(max(rest, key=lambda one: sets.index(one["set"]) if one["set"] in sets else len(people)))
        rest.remove(row[-1])
    return row


def prepare(folder: Path, out: Path, rehearsal: bool = False) -> dict:
    last = (HERE / "RULE.md").read_text(encoding="utf-8").replace("’", "'").strip().splitlines()[-1]
    fixed = FIXED.search(last)
    if not rehearsal and not fixed:
        sys.exit("RULE.md isn't fixed yet: its last line has to name Ramble's version and the date, and say FIXED.")
    accepted, faults, takes = read_accepted(HERE / "accepted.txt"), [], []
    people, first = people_of(folder, rehearsal)
    os.umask(0o077)
    (out / "sounds").mkdir(parents=True)
    row = order([one for one in people if not one["why"]])
    for one in row:
        for take in one["takes"]:
            # One person's reading aloud shows before each sitting whether the app listens.
            practice = take["kind"] == "aloud" and one is row[0]
            if take["kind"] not in ("whisper", "silent") and not practice:
                continue
            number, text = one["person"], take["text"]
            file = f"sounds/{number}-{take['at']:02d}.wav"
            if take["kind"] == "whisper" and not rehearsal and tuple(words(text)) not in accepted:
                faults.append(f"{number}: sentence {take['at'] - 1} isn't in accepted.txt")
            if not take.get("film"):
                faults.append(f"{number}: take {take['at']} has no film for Ramble")
            sound = first_microphone(folder / "recordings" / number / f"{take['id']}.wav")
            write(out / file, raised(sound))
            takes.append({"take": take["id"], "person": number, "at": take["at"], "kind": "practice" if practice else take["kind"],
                          "room": room_of(take) if take["kind"] == "whisper" else "", "under": take["noise"].get("under"),
                          "trouble": take.get("trouble", ""), "said": text, "seconds": round(len(sound) / RATE, 1), "sound": file})
    made = {"rehearsal": rehearsal, "rule": checksum("RULE.md"), "accepted": checksum("accepted.txt"), "fixed": last, "version": "" if rehearsal else fixed[1], "first": first,
            "people": [{key: one[key] for key in ("person", "set", "why")} for one in people], "takes": takes}
    keep(out, made)
    return dict(made, faults=faults)


def keep(out: Path, made: dict) -> None:
    (out / "takes.json").write_text(json.dumps(made, ensure_ascii=False, indent=1), encoding="utf-8")


def forget(number: str, out: Path) -> None:
    """Everything of one person goes, also what the apps wrote."""
    made = json.loads((out / "takes.json").read_text(encoding="utf-8"))
    gone = {take["take"] for take in made["takes"] if take["person"] == number}
    for take in made["takes"]:
        if take["person"] == number:
            (out / take["sound"]).unlink()
    for path in (out / "answers").glob("*.jsonl"):
        lines = path.read_text(encoding="utf-8").splitlines(True)
        path.write_text("".join(line for line in lines if json.loads(line).get("take") not in gone), encoding="utf-8")
    made["takes"] = [take for take in made["takes"] if take["person"] != number]
    for one in made["people"]:
        if one["person"] == number:
            one["why"] = "took the consent back"
    keep(out, made)
    print(f"{number}: {len(gone)} takes are gone, with everything that was written for them.")


def tell(made: dict) -> str:
    people, takes = made["people"], [take for take in made["takes"] if take["kind"] != "practice"]
    rooms = [take["room"] for take in takes if take["kind"] == "whisper"]
    troubled = sum(bool(take["trouble"]) for take in takes if take["kind"] == "whisper")
    counted = sum(not one["why"] for one in people)
    lines = ["A REHEARSAL, never to be counted as the real thing."] if made["rehearsal"] else []
    lines += [f"{len(people)} people sent something, {counted} count."]
    lines += [f"  {one['person']} doesn't: {one['why']}" for one in people if one["why"]]
    lines += ["Sentences: " + ", ".join(f"{rooms.count(room)} {room}" for room in ("quiet", "softer", "as loud", "outside")) + f". Found wrong and kept: {troubled}."]
    lines += [f"For each app: {len(takes)} takes, {sum(take['seconds'] for take in takes) / 60:.0f} minutes of sound."]
    lines += [f"RULE.md {made['rule'][:12]}, accepted.txt {made['accepted'][:12]}"]
    return "\n".join(lines + made["faults"])


if __name__ == "__main__":
    given = sys.argv[1:]
    path = lambda text: Path(text).expanduser().resolve()
    if len(given) == 3 and given[0] == "--forget":
        forget(given[1], path(given[2]))
    elif len(given) == 3 and given[0] == "--rehearsal":
        print(tell(prepare(path(given[1]), path(given[2]), True)))
    elif len(given) == 2:
        print(tell(prepare(path(given[0]), path(given[1]))))
    else:
        sys.exit(__doc__)
