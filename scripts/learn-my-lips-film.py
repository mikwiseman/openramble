#!/usr/bin/env python3
"""The films for EverydayLipsFilmTests, as `plan.json` and the files that it names.

    learn-my-lips-film.py rehearsal OUT
        Drawn pictures and two voices of this Mac. No lips in it say anything: it shows that everything goes its way.

    learn-my-lips-film.py film OUT --film FILM --times JSON --taught 0-39 --unseen 40-55 --faces TAR --voices WAV...
        FILM   one person who speaks, with sound
        JSON   {"said": [{"from": ms, "to": ms, "text": "..."}, ...]}: the sentences of the film
        TAR    other people's faces, cut before: takes.jsonl, and for each of its `crops` a .lip and a .face
        WAV    other people who speak aloud, 6 seconds or more of each

What it writes is as private as the film. It prints counts and seconds, and no word, name or path.
"""

from __future__ import annotations

import argparse
import array
import json
import math
import random
import re
import subprocess
import tarfile
import wave
from pathlib import Path

RATE = 16_000
CUT = 96 * 96


def run(*command: str) -> bytes:
    ran = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if ran.returncode:
        # Its message would name the film.
        raise SystemExit(f"{Path(command[0]).name} failed with {ran.returncode}")
    return ran.stdout


def sound(file: str) -> array.array:
    samples = array.array("f")
    samples.frombytes(run("ffmpeg", "-v", "error", "-i", file, "-vn", "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"))
    return samples


def level(samples: array.array) -> float:
    return 10 * math.log10(sum(x * x for x in samples) / max(1, len(samples)) + 1e-12)


def between(text: str) -> range:
    first, last = text.split("-")
    return range(int(first), int(last) + 1)


def joined(said: list[dict]) -> list[dict]:
    """The sentences one after another. Whoever says a short one goes on: a dictation lasts 4 to 10 seconds here."""
    out: list[dict] = []
    for one in said:
        last = out[-1] if out else None
        if last and last["to"] == one["from"] and one["to"] - last["from"] <= 10_000 and min(
            last["to"] - last["from"], one["to"] - one["from"]
        ) < 3_800:
            out[-1] = {"from": last["from"], "to": one["to"], "text": last["text"] + " " + one["text"]}
        else:
            out.append({key: one[key] for key in ("from", "to", "text")})
    return out


def film(args: argparse.Namespace) -> None:
    out = Path(args.out)
    said = json.loads(Path(args.times).read_text())["said"]
    heard = sound(args.film)

    def seconds(one: dict) -> float:
        return (one["to"] - one["from"]) / 1000

    def pictures(one: dict, name: str) -> str:
        run("ffmpeg", "-v", "error", "-y", "-ss", str(one["from"] / 1000), "-i", args.film, "-t", str(seconds(one)), "-an",
            "-vf", "fps=30", "-c:v", "libx264", "-preset", "veryfast", "-crf", "8", "-pix_fmt", "yuv420p", str(out / name))
        return name

    def voice(samples: array.array, name: str) -> str:
        with open(out / name, "wb") as file:
            samples.tofile(file)
        return name

    theirs = []
    taught = joined([said[n] for n in between(args.taught)])
    for n, one in enumerate(taught):
        samples = heard[one["from"] * RATE // 1000:one["to"] * RATE // 1000]
        if level(samples) < -50:
            raise SystemExit(f"sentence {n} has no sound")
        theirs.append({"sound": voice(samples, f"t{n}.f32"), "film": pictures(one, f"t{n}.mp4"), "said": one["text"]})

    # Other people, each once, the longest film of each.
    faces, people = [], {}
    with tarfile.open(args.faces) as tar:
        for line in tar.extractfile("takes.jsonl").read().splitlines():
            take = json.loads(line)
            if take["frames"] > people.get(take["person"], {"frames": 0})["frames"]:
                people[take["person"]] = take
        some = [n for n, one in enumerate(taught) if 4 <= seconds(one) <= 7.5]
        for take in sorted(people.values(), key=lambda take: -take["frames"]):
            n = next((n for n in some if seconds(taught[n]) * 25 <= take["frames"]), None)
            if n is None or len(faces) == 6:
                break
            some.remove(n)
            for kind in ("lip", "face"):
                (out / f"o{n}.{kind}").write_bytes(tar.extractfile(f"{take['crops']}.{kind}").read())
            faces.append({"sound": f"t{n}.f32", "cuts": f"o{n}", "said": taught[n]["text"]})

    # Their own face, but another sentence: a film that is at least as long.
    order = sorted(range(len(taught)), key=lambda n: seconds(taught[n]))
    pairs = [(order[i], order[i + len(order) // 5]) for i in range(len(order) // 3, len(order) - len(order) // 5, 3)]
    crossed = [{"sound": f"t{a}.f32", "film": f"t{b}.mp4", "said": taught[a]["text"]} for a, b in pairs[:5]]

    # Somebody else speaks, and they look on: one picture that is never quite the same, as a camera has it.
    still = out / "still.png"
    run("ffmpeg", "-v", "error", "-y", "-ss", str(said[between(args.taught)[0]]["from"] / 1000), "-i", args.film, "-frames:v", "1", str(still))
    run("ffmpeg", "-v", "error", "-y", "-loop", "1", "-framerate", "30", "-i", str(still), "-t", "7", "-vf", "noise=alls=6:allf=t",
        "-c:v", "libx264", "-preset", "veryfast", "-crf", "8", "-pix_fmt", "yuv420p", str(out / "still.mp4"))
    still.unlink()
    others, step = [], 6 * RATE
    for n, name in enumerate(args.voices):
        other = sound(name)
        parts = [other[at:at + step] for at in range(0, len(other) - step + 1, step)]
        others.append({"sound": voice(max(parts, key=level), f"v{n}.f32"), "film": "still.mp4"})

    unseen = [{"film": pictures(said[n], f"u{n}.mp4"), "said": said[n]["text"]} for n in between(args.unseen)]
    write(out, {
        "voice": [take["sound"] for take in theirs], "theirs": theirs, "otherFace": faces,
        "noFace": [{"sound": take["sound"], "said": take["said"]} for take in theirs[4:7]],
        "otherSentence": crossed, "otherVoice": others, "unseen": unseen,
    }, sum(seconds(one) for one in taught))


WORDS = """
Please move the meeting to Thursday afternoon and send the notes to the team before lunch.
The train was late again this morning, so I walked the last part along the river.
We should paint the kitchen wall in a warmer white before the new shelves arrive.
My sister planted three small apple trees behind the house and all of them survived the winter.
Could you ask the printer whether the posters will be ready by the end of the week?
I found the old map in a drawer and nobody remembers who drew the red line on it.
The bakery on the corner opens early, and the first bread is always gone within an hour.
Let us keep the second page simple and put the long table at the very end.
He repaired the radio with a paper clip and a little patience, and it still works.
There is a quiet place near the harbour where you can watch the boats come home.
Tell them the garden gate sticks when it rains and that they have to lift it a little.
The children built a tower of boxes that was taller than the door and very proud of it.
I would rather finish this letter today than carry it around for another whole week.
When the lights went out we lit some candles and played cards until midnight.
Our neighbour lends us his ladder every spring, and we bring him cherries in return.
The museum has a room full of clocks, and no two of them show the same time.
Please remind me to water the plants on the balcony and to close the windows.
She learned the song in one evening and sang it at the wedding without the words.
The road through the forest is longer, but in autumn nobody wants to take the other one.
We left the tent open for a minute, and a very curious goat ate our breakfast.
The new chairs look lovely, although nobody has managed to sit in them for long.
Write down what surprised you today, because tomorrow it will already seem ordinary.
My grandfather kept every ticket of every journey in a box under the stairs.
The soup needs more salt, a little lemon and at least another half an hour.
They closed the bridge for repairs, so the whole village now meets at the ferry.
I like the blue version better, but the green one is much easier to read outside.
The dog waits at the window every evening and knows exactly which bus is ours.
If the weather holds until Sunday, we can finally carry the piano across the yard.
Nobody noticed the small mistake on the cover until a child pointed at it.
The library stays open late on Wednesdays, and somebody always brings a cake.
He writes with a pencil because he likes the sound of it on thick paper.
We counted the steps to the lighthouse twice and got a different number each time.
The market sells the best tomatoes in August, and people come from far away for them.
Take the narrow street behind the church and then follow the smell of coffee.
The actor forgot his line, looked at the ceiling and invented something much better.
Before we leave, please check that the heating is off and the back door is locked.
"""


def rehearsal(args: argparse.Namespace) -> None:
    out = Path(args.out)
    there = {line.split()[0] for line in run("say", "-v", "?").decode().splitlines() if re.search(r"\ben_", line)}
    person, other = ([name for name in ("Samantha", "Karen", "Moira", "Tessa") if name in there] + [None])[0], next(
        (name for name in ("Daniel", "Fred", "Ralph", "Albert") if name in there), None)

    def says(text: str, who: str | None, name: str) -> str:
        spoken = out / "say.wav"
        run("say", *(["-v", who] if who else []), "-o", str(spoken), "--file-format=WAVE", "--data-format=LEI16@16000", text)
        with wave.open(str(spoken)) as file:
            whole = array.array("h", file.readframes(file.getnframes()))
        spoken.unlink()
        with open(out / name, "wb") as file:
            array.array("f", (x / 40_000 for x in whole)).tofile(file)
        return name

    # Stripes that move, 12 seconds of them. Not the same ones for everybody.
    for n in range(6):
        dice = random.Random(n)
        rows = [bytes(int(127 + 90 * math.sin(x / (3 + n) + shift)) for x in range(96)) for shift in (dice.random() * 6 for _ in range(300))]
        for kind in ("lip", "face"):
            (out / f"c{n}.{kind}").write_bytes(b"".join(row * 96 for row in rows))
    sentences = WORDS.strip().splitlines()
    theirs = [{"sound": says(text, person, f"t{n}.f32"), "cuts": f"c{n % 5}", "said": text} for n, text in enumerate(sentences)]
    write(out, {
        "isRehearsal": True, "voice": [take["sound"] for take in theirs], "theirs": theirs, "otherFace": [], "otherSentence": [],
        "noFace": [{"sound": take["sound"], "said": take["said"]} for take in theirs[:2]],
        "otherVoice": [{"sound": says(text, other, f"v{n}.f32"), "cuts": "c5"} for n, text in enumerate(sentences[:2])] if other else [],
        "unseen": [{"cuts": f"c{n}", "said": sentences[n]} for n in range(4)],
    }, sum((out / take["sound"]).stat().st_size / 4 / RATE for take in theirs))


def write(out: Path, plan: dict, seconds: float) -> None:
    (out / "plan.json").write_text(json.dumps(plan))
    counts = ", ".join(f"{name} {len(takes)}" for name, takes in plan.items() if isinstance(takes, list) and name != "voice")
    print(f"{counts}; {seconds / 60:.1f} minutes to learn from, {sum(f.stat().st_size for f in out.iterdir()) / 1e6:.0f} MB")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    kinds = parser.add_subparsers(dest="kind", required=True)
    kinds.add_parser("rehearsal").add_argument("out")
    real = kinds.add_parser("film")
    real.add_argument("out")
    for name in ("film", "times", "taught", "unseen", "faces"):
        real.add_argument(f"--{name}", required=True)
    real.add_argument("--voices", required=True, nargs="+")
    args = parser.parse_args()
    {"film": film, "rehearsal": rehearsal}[args.kind](args)


if __name__ == "__main__":
    main()
